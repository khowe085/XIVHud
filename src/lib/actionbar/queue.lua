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

--[[ The action queue: FFXIV's, for FFXI. A bar press made during a cast or the
     lock after it is held, and goes as invoked the moment the lock clears.

     No packet says a lock is over, so its LENGTH is the one constant here, and
     it is measured from the finish packet with nothing taken off for latency.
     The server starts the lock no later than it sends that packet, so a release
     can only arrive late, by about a round trip, and never early. Everything
     else is a packet: what went out, what started, what finished and what was
     refused - a macro's as much as a bar's. A cast time bounds only how long a
     spell or a start may go unanswered when lag loses its packet. A weaponskill
     whose target dies before it lands has no finish to measure from, and the
     death's packet stands in for it (see target_died).

     It holds ONE press, the newest, and sends it once. It never waits long on
     a recast, which is the defect that made Selindrile's MiniQueue unusable: a
     press whose recast runs more than RECAST_GRACE past the lock goes out as it
     always did and the game refuses it, and a held press whose recast is that
     far off when the lock clears is dropped. A press whose recast ends inside
     the lock, or within RECAST_GRACE after it, is held, since sent it could only
     be refused, and its release waits for the recast. With nothing busy that
     is a lock of nothing: a press within RECAST_GRACE of ready is held for its
     recast too, bar one within NEAR_READY, which goes as it is and the game
     takes. A weaponskill under its TP goes
     nowhere, for want of anything to wait on, and so does one under a status
     GearSwap would abort it on, or aimed at a target the game has just said fell,
     as does a spell aimed at a monster it has just said fell. So does a
     weaponskill the service's range gate refuses (`deps.too_far`), which
     tells chat why. A
     cursor slot is judged the same way at OK, when its command is really sent,
     rather than at the press. A held weaponskill or spell whose target has
     died since is dropped rather than sent at the corpse.

     A mash sends its action once: another press of what the bar last sent
     and the game took, at the same target, queues nothing until that action
     could go again. See repeats. A spell's or an ability's pick is no mash
     where its cursor was raised after that cast finished: see MASH.

     What is sent for a target names it by a word of the game's own - <t>,
     <lastst>, <p1> - and never by its id, which only GearSwap reads: see
     aimed. A press no word names the target of goes nowhere.

     Where the action service's spell tier walk has a lower tier to offer
     (`deps.lower`), that tier takes the place of a cursor's spell at OK, and
     of a held one that would otherwise be dropped on its recast.

     It stands aside for a packet the bar did not send, so that an addon acting
     on its own cannot take every window from a held press: see on_outgoing. ]]

--[[ The seconds after a finish before the next action goes: too long costs a
     moment and too short loses the press. These are the shipped lengths, and
     `//hud queue lock` stores a player's own over them, one kind at a time.

     `spell` is measured (Kevin's logs, 2026-10-31). The server answers on a 0.4s
     beat. A send that makes the beat near +2.8 after the finish is a coin toss
     (refused up to +2.58, accepted down to +2.19), and every send from +2.66 on
     makes the next one and was accepted. 3.0 lost a further beat as often as not.

     `weaponskill` is measured too: sends at +2.09 went one each way, shorter ones
     were refused, and all 27 releases at 2.4 were accepted.

     `interrupted` takes the spell's: after a real interrupt a send was refused up
     to +2.23 and accepted down to +2.01, and Selindrile's 1.75 lost the press.

     `ability` is measured: all 9 spells held at 0.4 started, about 0.8s sooner than
     at 1.0, and it ships a step above that.

     `item` rests on two samples: a spell +0.64 after one started and an ability
     +0.86 after one went, so it sits above them rather than at them. It is the
     lock after an item that is used up. The use of a piece of GEAR, a ring's
     enchantment, takes the spell's (Kevin, 2026-12-13): after five uses of an
     Echad, a Caliber or a Facility Ring the game refused a spell released
     1.03s on and Origin 0.99, 1.50 and 2.25s on, and took Origin 2.80 and
     4.19s on, while this second held after every item used up - Prism Powder
     behind Silent Oil 21 times of 21, an Origin sent 1.02s after Echo Drops
     (his session of 2026-12-12 and 12-13). UNVERIFIED that the spell's is the
     right length there: those sends bracket the game's between 2.25 and 2.80.

     `ranged` is UNVERIFIED: Selindrile's is the only figure there is, and it is
     rounded up to a second.
     `//hud queue debug` brackets the real one. ]]
local LOCK_SECONDS = {
  spell = 2.7,
  weaponskill = 2.4,
  ability = 0.5,
  item = 1,
  ranged = 1,
  interrupted = 2.7,
}
-- The order `//hud queue lock` and the settings window list them in.
local LOCK_KINDS = { "spell", "weaponskill", "ability", "item", "ranged", "interrupted" }
-- What the command takes, the window steps through and a stored length is held to.
local LOCK_RANGE = { min = 0, max = 5, step = 0.1 }

--[[ How long a press may take to be seen leaving. A GearSwap filter cancels a
     press with no packet at all, and the next press must not wait out an answer
     that cannot come. UNVERIFIED: a guess past the client's send cadence. ]]
local LEAVE_BACKSTOP = 0.6
-- How long what left may go unanswered, and how long after a spell left its
-- target's death can still be why it never started (see unanswerable).
local ANSWER_BACKSTOP = 2
-- How long a cursor's token may go without its arrow's number.
local ARROW_BACKSTOP = 2
-- Past the longest cast there is, and the longest a press is held.
local FINISH_BACKSTOP = 30
--[[ How long a start keeps the bar busy without its finish (Kevin, 2026-11-06:
     lag lost finishes, and FINISH_BACKSTOP made each one 30s of a dead bar).
     Fast Cast shortens a spell's resource cast time, so SPELL_SLACK covers what
     follows it: two of the server's 0.4s beats. With no Fast Cast on the cast
     the finish packet follows the cast time by 0.42 to 0.77s, 27 times of 27
     (Kevin's log of 2026-11-26), and at one beat this wait ran out ahead of
     every one of them. That is measured from the START. The wait on a spell
     sent and never answered shares the constant and runs from the SEND, about
     0.6s sooner, so with no Fast Cast it still ends ahead of the finish: it
     moved with this one for the cost alone (Kevin, "Both at 0.8s"), not on
     that evidence. The wait's end is taken for the lost finish and starts
     that kind's lock, since the server locked from the real one. A finish later
     than this still locks: a start stays open for one until FINISH_BACKSTOP,
     though a spell finish then has to name the spell the start named.
     UNVERIFIED: what lengthens a cast (Addle, an Arts penalty). A cast that
     overruns its wait, or a finish lag delays past the wait and the lock,
     releases a held press inside the cast, where it is refused and GearSwap
     leaves its midcast set.

     A spell that has been SEEN to finish waits only as long as it took, and
     SPELL_SLACK, where that is sooner than the resource's time (Kevin,
     2026-11-26). Two Anvil Lightnings whose finish never came each kept the
     bar busy the resource's 6s, the 0.8s and the lock, where with Fast Cast
     the 19 that did finish took 1.53 to 1.69s. It goes by the LONGEST it has
     seen since the last clear and never the last (Kevin's pick), so a cast
     made at once shortens nothing (nor teaches anything: QUICKEST_CAST), and
     one slow cast is waited on until the next clear. A cast longer than any
     seen (Fast Cast gear gone, a buff that shortened the casts seen worn
     off, a slow) ends the wait early as one overrunning the resource's time
     does, and its finish, late as it is, teaches the longer time. The wait
     on a spell sent and never answered does NOT go by it (Kevin): that one
     runs from the send, and would have to cover the time to the start as
     well. UNVERIFIED in a live client.

     WEAPONSKILL_BACKSTOP is three of the server's 0.4s beats: about 80
     weaponskills in Kevin's log of 2026-11-10 each finished within 0.89s of
     starting, and at 3s one whose finish never came held the bar 5.4s.
     ITEM_SLACK is a guess, as are the items resource's `cast_time` being the
     seconds from an item's start to its finish and a category 9 start naming
     its item in `targets[1].actions[1].param`. ]]
local SPELL_SLACK = 0.8
local WEAPONSKILL_BACKSTOP = 1.2
local ITEM_SLACK = 1
--[[ The least share of its resource time a cast is taken to need: casting
     time reduction stops at 80% (bg-wiki's Fast Cast page). A finish sooner
     after its start than that was most likely a cast made at once -
     Chainspell, Quick Magic - which says nothing of how long the next takes,
     and learned as the first one seen it would end that next cast's wait
     inside the cast. Whatever made it that quick, not learning it is the
     safe side: the wait stays the resource's (Kevin, 2026-11-26: "Ignore
     it"). ]]
local QUICKEST_CAST = 0.2
--[[ How soon the server finishes a weaponskill it has started: its beat. The
     client saw 233 of Kevin's finish 0.44s after their start at the median
     (2026-11-17). ]]
local WEAPONSKILL_BEAT = 0.4
--[[ How long past the lock a press waits for its own recast. Shell V cast on
     target after target ends its recast just after its lock, and sent on it the
     press was refused (Kevin, 2026-11-07). Without haste that was 1.28 to 1.31s
     after, eleven times of eleven, so 2 (Kevin, 2026-11-08). Addle II on one mob
     and then the next ended its recast 2.27 or 2.28s after, four times of four,
     each sent and lost, so 2.5 (Kevin, 2026-12-23). A press whose recast runs
     longer is sent to be refused, and a held one whose recast is still that far
     off when the lock clears is dropped - unless the spell tier walk has a
     lower tier to stand in for either. ]]
local RECAST_GRACE = 2.5
--[[ How near ready a press goes as it is with nothing busy, where a lock would
     have held it. The client's figure runs behind the server's: 13 presses of
     13 with 0.08 to 0.73s of recast left went and started (Kevin's logs,
     2026-11-24 and 11-25). Further off than this and within RECAST_GRACE it is
     held for its recast instead: GearSwap aborts a spell with more than 0.8s
     left, with a line of chat, and eight of eight in those logs cost a second
     press. UNVERIFIED for an ability, whose own figure there is 0.5s. ]]
local NEAR_READY = 0.7
--[[ How long after the bar sends anything a packet that leaves is still the
     bar's own. A press's packet follows it inside a frame or two, but GearSwap
     may put another action in a press's place and send the press itself after
     it: Kevin's uses Berserk for a weaponskill and sends the weaponskill 1.08
     to 1.12s after the ability left, 69 times of 69 (2026-11-21). A guess past
     that. ]]
local OWN_SECONDS = 2
--[[ How much of a lock's end a press goes as it is in, while standing aside.
     GearSwap's own cast comes a tenth or two before the lock's end, so a mash
     has a press in this second ahead of it. No earlier in the lock: Kevin's
     GearSwap answers a weaponskill by using a buff in its place, sending the
     weaponskill again 1.1s later and dropping every other weaponskill press
     for 5s, and sent sooner than this that second send would land in the lock
     too (Kevin, 2026-11-22). ]]
local ASIDE_SECONDS = 1
--[[ What tells a mash - one table for the three, because `new` below already
     closes over sixty of this file's locals, and sixty is all Lua 5.1 gives
     one function: a sixty-first and the file does not load.

     `gap` is how far apart the taps of a mash come, at most. Of the gaps
     between two taps of one action in Kevin's log of 2026-11-28 to 12-01,
     13,364 were 0.1 to 0.3s and 314 more were under 0.5. A tap later than
     this after the last is a press made on purpose.

     `tp_kept` is how long past its lock a weaponskill's mash is kept off the
     TP it left. That TP can be the player's to spend at once: a Black Halo
     that kept its TP - "probably" Fotia gear, with its "1% chance of making
     it so that the WS doesn't deplete TP" (Kevin) - then had 84 taps
     swallowed over 17s (his log, 2026-12-03 20:53). So the rule gives way
     after this (Kevin, 2026-12-04: "Put a 1 second limit on it").

     `picks` is the kinds whose pick is no mash where its cursor was raised
     after the cast before it finished: one made on seeing how that cast
     went. Silence was resisted and picked again eight times in one night,
     and Cure IV twice, each cursor raised 1.0 to 2.1s after the finish, and
     each pick went nowhere (his log of 2026-12-22). So a spell's or an
     ability's is held like any other press (Kevin, 2026-12-23: "Hold the
     re-pick"). A cursor raised before the finish keeps the rule, whenever
     its OK lands: eleven times that night he picked a spell again while it
     was still casting, nine of them OK'd 0.2 to 0.6s before its finish, and a
     moment later each would have been cast twice ("Cursor raised after"). A
     pet command's pick is an ability's here, as its packet is (the author's
     reading). A weaponskill's pick keeps the rule too, the TP rule having
     counted a pick from the start, and so do an item's and a ranged
     attack's, of which nothing was asked. ]]
local MASH = { gap = 0.5, tp_kept = 1, picks = { spell = true, ability = true } }

local MODES = { "off", "on", "debug" }
local KNOWN_MODES = { off = true, on = true, debug = true }

-- What can be held: the bar types that are the game's own actions.
local HELD_TYPES = { ma = true, ja = true, ws = true, pet = true, item = true, ra = true }
-- The kind of packet each of them goes out as, and is answered by.
local PACKET_KINDS = { ma = "spell", ja = "ability", ws = "weaponskill", pet = "ability", item = "item", ra = "ranged" }

-- GearSwap's st_targs: the targets the player picks with a cursor.
local CURSOR_TARGETS = { st = true, stpc = true, stal = true, stnpc = true, stpt = true }
-- The numbers the game has sent back when OK is pressed: see on_text.
local NUMBERS_AT_OK = 2
-- What any weaponskill takes.
local WEAPONSKILL_TP = 1000
--[[ The statuses no weaponskill goes under: the ones Selindrile's GearSwap
     aborts one on, his disable_list and check_amnesia's two, under the ids
     Windower's buffs resource gives those names. Reach is deliberately not a
     test: the client misjudges some monsters'. The range gate (`deps.too_far`)
     asks a far wider distance, for a target that changed. ]]
local WEAPONSKILL_STOPPERS = {
  [2] = "sleep",
  [7] = "petrification",
  [10] = "stun",
  [14] = "charm",
  [16] = "amnesia",
  [17] = "charm",
  [19] = "sleep",
  [28] = "terror",
  [193] = "lullaby",
  [261] = "impairment",
  [633] = "animated",
}
-- Idle and engaged, the two his check_disable lets an action through in.
local ACTING_STATUSES = { [0] = true, [1] = true }

-- The 0x028 categories, as atom0s' GP_SERV_COMMAND_BATTLE2 notes number them.
local START_KINDS = { [7] = "weaponskill", [8] = "spell", [9] = "item", [12] = "ranged" }
local FINISH_KINDS = {
  [2] = "ranged",
  [3] = "weaponskill",
  [4] = "spell",
  [5] = "item",
  [6] = "ability",
  -- A monster skill of your own, in Monstrosity.
  [11] = "weaponskill",
  [14] = "ability",
  [15] = "ability",
}
-- A start-shaped packet carrying this param is the interrupt of that start.
local INTERRUPT_PARAM = 28787
local SPELL_FINISH = 4

local ACTION_OUT = 0x01A
local ITEM_OUT = 0x037
-- GearSwap's outgoing_action_category_table, and its 0x037 for an item.
local OUTGOING_KINDS = { [3] = "spell", [7] = "weaponskill", [9] = "ability", [16] = "ranged", [25] = "monster skill" }
-- 1-based, header included.
local TARGET_OFFSET = 5
local CATEGORY_OFFSET = 11
local PARAM_OFFSET = 13
local ACTOR_OFFSET = 5
local MESSAGE_OFFSET = 25
-- Who a 0x029 is about, at 0x08.
local ABOUT_OFFSET = 9
-- The order of a 0x063 that lists the buffs on you, and how many it lists.
local BUFFS_ORDER = 9
local BUFF_SLOTS = 32
-- A 0x053's parameter at 0x04 and its message at 0x0C.
local SYSTEM_PARAM_OFFSET = 5
local SYSTEM_MESSAGE_OFFSET = 13

-- GearSwap's `unable_to_use` (statics.lua): the 0x029 messages that mean the
-- last action did not happen. 94 stays out, as it does there: it answers an
-- engage.
local REFUSALS = {}
for message in
  ([[
  12 16 17 18 34 35 40 47 48 49 55 56 62 71 72 76 78 84 87 88 89 90 91 92 95 96
  104 106 111 128 154 155 190 191 192 193 198 199 215 216 217 218 219 220 233 246 247
  307 308 313 315 316 325 328 337 338 346 347 348 349 356
  410 411 428 429 443 444 445 446
  514 516 517 518 523 524 525 547 561 568 569 574 575 579 580 581
  649 660 661 662 665 666 700 701 717
]]):gmatch("%d+")
do
  REFUSALS[tonumber(message)] = true
end

--[[ The 0x053 messages that say a Trust was not called, by LandSandBoat's
     system message table: seeking a party, just after an invite, the maximum
     number already called, that alter ego already out, enmity held, and a
     caster neither solo nor the party leader. GearSwap's own handler takes
     the last four for the cast interrupted (packet_parsing.lua); the first
     two rest on that table alone (Kevin, 2026-11-13). ]]
local TRUST_REFUSALS = { [296] = true, [297] = true, [298] = true, [299] = true, [300] = true, [301] = true }

--[[ The 0x029 messages that say their target died, the Debuffed addon's list:
     defeats, falls to the ground, and that fall after a spell, a weaponskill,
     an added effect or an ability. ]]
local DEATHS = { [6] = true, [20] = true, [113] = true, [406] = true, [605] = true, [646] = true }
-- How long a death is remembered: as long as a press can be held for it.
local FALLEN_SECONDS = FINISH_BACKSTOP
--[[ How long after a death a weaponskill pressed at the corpse goes nowhere,
     or a spell pressed at a monster's (see lost_on_a_corpse), and how old a
     death may be for a spell sent at that monster to be given up as
     unanswered (see unanswerable).
     Far short of the memory: a mob back up under its id inside that - an NM
     popped again, one that reraises - would take neither from the bar
     until it acted. It was 2 (Kevin, 2026-11-16) until a run on it: 52
     weaponskill presses came up to 1.76s after the death, nine of them past
     a second, and the last mob of a pull leaves the target on the corpse
     (Kevin, 2026-11-18). ]]
local CORPSE_SECONDS = 3
-- An id from here up is a monster's, an NPC's or a pet's, never a player's.
local FIRST_NPC_ID = 0x01000000
--[[ The 0x029 message that says the game picked your next target for you. Ten
     of ten in Kevin's logs came the second the chat log said "Auto-targeting
     the <mob>." (2026-11-22). ]]
local AUTO_TARGET = 234
--[[ The 0x029 messages the game answers a melee round with when its mob is
     too far or out of sight. Four of four and six of six in Kevin's log came
     the second the chat log said "is out of range." and "Unable to see"
     (2026-11-23). UNVERIFIED: that each names the mob the server has you on
     at 0x08, as a death and an auto-target name theirs; no log has printed
     it. ]]
-- `too_far` is no round's message: it is the one a weaponskill that cannot
-- land for distance is answered with, in a finish naming no spell, and sits
-- here because `new` can close over no more of this file's locals.
local FIGHTING_MESSAGES = { [4] = "out of range of", [5] = "unable to see", too_far = 78 }
local MELEE_ROUND = 1
-- The outgoing 0x01A categories that move your target or your stance, as
-- Windower's packets library names them (fields.lua, enums.action).
local TARGETING_OUT = { [2] = "engage", [4] = "disengage", [12] = "assist", [15] = "switch target" }
-- An incoming 0x058 by the same library: whose target it sets at 0x04, and
-- the target at 0x08.
local SET_FOR_OFFSET = 5
local SET_TARGET_OFFSET = 9

local function u16(data, offset)
  local low, high = data:byte(offset, offset + 1)
  return low + high * 256
end

local function u32(data, offset)
  local b1, b2, b3, b4 = data:byte(offset, offset + 3)
  return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

local function first_action(act)
  local target = type(act.targets) == "table" and act.targets[1] or nil
  local actions = type(target) == "table" and target.actions or nil
  local action = type(actions) == "table" and actions[1] or nil
  return type(action) == "table" and action or {}
end

local function first_message(act)
  return first_action(act).message
end

-- The id of who an action is aimed at.
local function first_target(act)
  local target = type(act.targets) == "table" and act.targets[1] or nil
  return type(target) == "table" and target.id or nil
end

local function cast_seconds(deps, kind, id)
  if deps.cast_seconds == nil or type(id) ~= "number" then
    return nil
  end
  local seconds = deps.cast_seconds(kind, id)
  return type(seconds) == "number" and seconds >= 0 and seconds or nil
end

-- How long the start `act` of `started` may go unfinished. `seen` is the
-- longest that spell has been seen to take, where it has been seen to finish,
-- and the second answer is that time where the wait goes by it.
local function finish_backstop(deps, started, act, seen)
  if started == "weaponskill" then
    return WEAPONSKILL_BACKSTOP
  end
  if started == "spell" or started == "item" then
    local seconds = cast_seconds(deps, started, first_action(act).param)
    if seconds ~= nil then
      if started == "spell" and seen ~= nil and seen < seconds then
        return seen + SPELL_SLACK, seen
      end
      return seconds + (started == "item" and ITEM_SLACK or SPELL_SLACK)
    end
  end
  return FINISH_BACKSTOP
end

local function new(deps)
  local self = { modes = MODES, lock_kinds = LOCK_KINDS, lock_range = LOCK_RANGE }

  local held = nil
  -- The press that last went out, for as long as nothing has answered it.
  local going = nil
  --[[ The bar's press that last reached the game - sent on its way, or let
       through on a recast nearly up - with the id it was pinned to and when.
       Its `state` is "awaited" while an answer to it is; "passed" once
       another action's answer has come in its place with its own packet
       still to be seen, which GearSwap may yet send (see on_outgoing); and
       nil once it is answered, refused or given up. `left_until` is how
       long that answer is due for, from when its packet was seen leaving. ]]
  local last = nil
  --[[ That press once the game took it: its record and target, when its cast
       started (nil for an action with no start), when the game said it
       finished (`landed_at`, nil where that was only counted) and when its
       own lock ends (both nil while it casts). `tp_free` says a repeat may
       go on the TP in hand after it: that TP has been seen spent since, or
       the taps stopped (count_tap). See repeats. ]]
  local flown = nil
  -- The bar's last tap of a held kind, whatever came of it: what was tapped,
  -- at whom and when. See count_tap.
  local tapped = nil
  -- A cursor this opened, waiting for OK.
  local cursor = nil
  -- A cursor's pick that no word named at OK, waiting a frame for one.
  local picked = nil
  -- Each nil until its packet sets it, and the moment it stops counting after.
  local sent_until, acting_until, lock_until = nil, nil, nil
  -- Until when a finish still answers the last start, which outlasts `acting_until`.
  local open_until, acting_kind = nil, nil
  -- The id the last start named, which a finish must name once its wait has locked.
  local acting_id = nil
  -- When the last start came.
  local acting_at = nil
  -- The longest each spell has been seen to take from its start to its
  -- finish, by id, since the last clear: see SPELL_SLACK.
  local seen = {}
  -- The seen time the last start's wait goes by, where it goes by one.
  local acting_seen = nil
  -- Whether what `sent_until` waits on has been seen leaving the client.
  local sent_left = false
  -- The id of the spell `sent_until` waits on, whose finish can come without its start.
  local sent_spell = nil
  --[[ Whose death would leave the action `sent_until` waits on unanswered
       (see lost_on_a_corpse), or nil: that target's id, the action's kind,
       and when the action was seen leaving. And the id the weaponskill
       started is aimed at. ]]
  local sent_target, acting_target = nil, nil
  local finished_at = nil
  -- The buffs the last 0x063 listed, or nil before one has come.
  local listed = nil
  -- When each target fell, by id, as a 0x029 said.
  local fallen = {}
  -- Standing aside: a packet the bar did not send has left. See on_outgoing.
  local aside = false
  -- Whether the lock running is one nothing stands aside in: an interrupt's, or
  -- the one after a piece of gear's use. See yielding.
  local unyielding = false
  -- When the bar last sent anything, and whether the packet `sent_until`
  -- waits on an answer to was its own.
  local bar_sent_at, sent_ours = nil, false
  -- The last thing debug said of the mob the server has you fighting.
  local fighting = nil

  local function now()
    return deps.now()
  end

  function self.defaults()
    return { queue = "on" }
  end

  --- The mode in force. A value that is not a mode reads as off, since this holds
  --- presses back, and so does a queue with no packets coming, whatever the file
  --- says: it would see no cast and no lock, and a cursor slot's OK would reach
  --- the game as a /ta.
  function self.mode()
    if deps.no_packets then
      return "off"
    end
    local live = deps.config()
    local mode = type(live) == "table" and live.queue or nil
    return KNOWN_MODES[mode] and mode or "off"
  end

  function self.enabled()
    return self.mode() ~= "off"
  end

  --- The length in force. Nothing is seeded, so a kind never set follows the
  --- shipped length, and a hand-broken one reads as it.
  function self.lock(kind)
    local live = deps.config()
    local stored = type(live) == "table" and live.queue_locks or nil
    local seconds = type(stored) == "table" and stored[kind] or nil
    if type(seconds) == "number" and seconds >= LOCK_RANGE.min and seconds <= LOCK_RANGE.max then
      return seconds
    end
    return LOCK_SECONDS[kind]
  end

  --- The lock a finish of `kind` starts, `id` being what that finish names, and
  --- whether it was the use of a piece of gear: that locks as a spell does (see
  --- LOCK_SECONDS), and an item nothing can place is taken for one that is used
  --- up.
  local function lock_after(kind, id)
    local gear = kind == "item" and deps.is_gear ~= nil and type(id) == "number" and deps.is_gear(id) == true
    return self.lock(gear and "spell" or kind), gear
  end

  local function note(line)
    if self.mode() == "debug" then
      deps.log(("queue %.2f: %s"):format(now(), line))
    end
  end

  --- A line for the debug log from the action service's side of a press,
  --- said as this says its own.
  self.note = note

  -- How long after the last finish this happened: printed on what went out,
  -- what started and what was refused, which together bracket the real lock.
  -- Signed, since a finish a death is taken for can lie a beat ahead.
  local function since_finish()
    if finished_at == nil then
      return ""
    end
    return (" %+.2fs after finish"):format(now() - finished_at)
  end

  local function running(until_at)
    return until_at ~= nil and now() < until_at
  end

  --- Nothing can be sent yet: an action is unanswered, casting, or locking.
  function self.busy()
    --[[ A start's wait that ran out since the last tick is already locking,
         unless it was the 30s backstop, which drops rather than locks. ]]
    local waited = acting_until
    if waited ~= nil and open_until ~= nil and waited < open_until then
      waited = waited + lock_after(acting_kind, acting_id)
    end
    return running(sent_until) or running(waited) or running(lock_until)
  end

  --- A press or a release on its way out, with the id it is pinned to.
  --- Nothing says how soon `outgoing chunk` fires after one, and a second
  --- press inside that gap must not go straight out too.
  local function leaving(record, target)
    bar_sent_at = now()
    sent_until, sent_left, sent_spell, going = bar_sent_at + LEAVE_BACKSTOP, false, nil, record
    sent_target = nil
    last = { record = record, target = target, at = bar_sent_at, state = "awaited" }
  end

  local function answered()
    sent_until, going, sent_target = nil, nil, nil
    sent_ours = false
    if last ~= nil then
      last.state = nil
    end
  end

  --[[ A send the action service makes itself: a warmed-up piece's use, which
       is no press of this queue's, the service having a GearSwap hold to keep
       on the piece until it goes. The service sends it once nothing here is
       busy, ahead of whatever is held (Kevin, 2026-12-18: "Ring's use
       first"), and says so here: the bar is busy for it as for a press on its
       way out, what is held waits behind it, and its packet is the bar's own,
       which nothing stands aside for. Told of one while something is busy,
       this keeps the wait it has. ]]
  function self.own_send()
    if not self.enabled() or self.busy() then
      return
    end
    bar_sent_at = now()
    sent_until, sent_left, sent_spell, sent_target = bar_sent_at + LEAVE_BACKSTOP, false, nil, nil
    --[[ Nothing was busy, so a press still read as going is one whose wait
         ran out with no packet seen. The bar's last press keeps its answer,
         though: one let through on a recast nearly up starts no wait, and may
         be on its way yet. ]]
    going = nil
  end

  -- A send has been seen leaving the client and nothing has answered it yet.
  local function unanswered()
    return sent_left and running(sent_until)
  end

  -- A start that is over, by its finish or without one.
  local function ended()
    acting_until, open_until, acting_kind, acting_id, acting_target = nil, nil, nil, nil, nil
    acting_at, acting_seen = nil, nil
  end

  --[[ The started spell's own finish says how long it took, whether or not
       its wait had run out by then. One made at once says nothing:
       QUICKEST_CAST.

       A finish is timed from the open start whatever was sent meanwhile
       (Kevin, 2026-11-26: "Fall back to listed time"). A start whose finish
       never came stays open for one until FINISH_BACKSTOP, so the same spell
       cast again inside that, its own start lost, finishes against the old
       start and reads far slower than it is: two packets lost in a row, and
       until the next clear the spell waits that or the resource's time,
       whichever is sooner. No packet tells that finish from the
       open start's own late one, which has to be learned: a cast that
       outlasts its seen time is counted finished early, a press held through
       it goes out into the cast, and unlearned every cast of the spell would
       go the same way. A rule to tell them apart was tried, and each form of
       it left some such cast unlearned. ]]
  local function learn_cast_time(finish)
    if acting_kind ~= "spell" or acting_id == nil or finish.param ~= acting_id then
      return
    end
    local resource_seconds = cast_seconds(deps, "spell", acting_id)
    local took = now() - acting_at
    if resource_seconds ~= nil and took >= resource_seconds * QUICKEST_CAST then
      seen[acting_id] = math.max(seen[acting_id] or 0, took)
    end
  end

  --[[ Whether that target is dead, by the game's word alone. The client's mob
       table is not asked: it shows a mob dead a third of a second or more
       before the packets of the weaponskill that killed it arrive, which ended
       21 of 65 waits early over a weekend (Kevin, 2026-11-16). One the game
       has said nothing of lives. ]]
  local function dead(id)
    if id == nil then
      return false
    end
    local fell_at = fallen[id]
    return fell_at ~= nil and now() - fell_at < FALLEN_SECONDS
  end

  -- A target the game says died. The stale ones go as a new one comes.
  local function fell(id)
    local clock = now()
    for other, at in pairs(fallen) do
      if clock - at >= FALLEN_SECONDS then
        fallen[other] = nil
      end
    end
    fallen[id] = clock
  end

  --[[ Whether an action of that kind is lost on that target once it is dead:
       a weaponskill on any, a spell on a monster's alone, since a Raise is
       aimed at a player's corpse. The rest are the game's to refuse. ]]
  local function lost_on_a_corpse(kind, target)
    if kind == "weaponskill" then
      return true
    end
    return kind == "spell" and (target or 0) >= FIRST_NPC_ID
  end

  -- Whether a held press is pinned to a corpse it can do nothing with.
  local function at_a_corpse(press)
    return lost_on_a_corpse(PACKET_KINDS[press.record.type], press.target) and dead(press.target)
  end

  --[[ What keeps a press from a target that has only just fallen, or nil. 44
       weaponskills went out at a corpse over a weekend (Kevin, 2026-11-16),
       each costing GearSwap its precast and a packet the server ignores, and
       about 13 of them were pressed after the game's word, all inside half a
       second of it. A spell pressed at a monster's corpse is not answered
       either, and held the bar its cast time: 8.3s behind a Fire V OK'd 0.61s
       after the death (Kevin, 2026-12-11). A target nothing names is the
       game's. The id sets the line beside its `fell`, and the age says how
       long after a death presses still come. ]]
  local function at_the_fallen(record, target)
    local fell_at = target ~= nil and fallen[target] or nil
    if fell_at == nil or not lost_on_a_corpse(PACKET_KINDS[record.type], target) then
      return nil
    end
    local ago = now() - fell_at
    if ago >= CORPSE_SECONDS then
      return nil
    end
    return ("the target died (%d fell %.2fs ago)"):format(target, ago)
  end

  -- Whether a press is of the action `sent` was, at the same target: the
  -- word it was typed with, and the id that word was pinned to.
  local function same_press(sent, record, target)
    local first = sent.record
    return first.type == record.type
      and first.action == record.action
      and first.target == record.target
      and sent.target == target
  end

  --[[ A mash. Held, a second tap would spend a weaponskill's TP or an item
       again, since neither has a recast to stop it. Sent, it could only be
       refused, and GearSwap takes that refusal for the end of the cast and
       swaps out of the midcast set. So it goes nowhere, for as long as the
       bar's last press is on its way: while its send is unanswered or its
       packet's answer is due, and for LEAVE_BACKSTOP after one let through
       on a recast nearly up, on which no wait runs until its packet is
       seen. No longer than that: GearSwap cancels a press it will not send
       with no packet at all - Kevin's drops an ability more than 0.5s from
       ready - and the taps after it must not wait on a send that is not
       coming. Once the game has taken the press, see repeats. ]]
  local function already_going(record, target)
    if last == nil or last.state ~= "awaited" or not same_press(last, record, target) then
      return false
    end
    if running(last.left_until) or (going == last.record and running(sent_until)) then
      return true
    end
    return now() - last.at < LEAVE_BACKSTOP
  end

  --[[ Whether a packet of `kind` naming `id` is of the bar's last press: of
       its kind, and of its name where the id has one. GearSwap may put
       another action in a press's place - a buff for a weaponskill, a lower
       tier for a spell - and that is not the press. ]]
  local function of_last(kind, id)
    if last == nil or PACKET_KINDS[last.record.type] ~= kind then
      return false
    end
    local name = id ~= nil and deps.name_of(kind, id) or nil
    return type(name) ~= "string" or name:lower() == tostring(last.record.action):lower()
  end

  --[[ The bar's last press, where a start or a finish of `kind` naming `id`
       answers it, or nil. It is still awaited, and its packet's answer is
       due, or it went less than OWN_SECONDS ago. ]]
  local function answers_last(kind, id)
    if not of_last(kind, id) or last.state ~= "awaited" then
      return nil
    end
    if not running(last.left_until) and now() - last.at >= OWN_SECONDS then
      return nil
    end
    return last
  end

  -- Whether the start still open is the one the bar's last press began.
  local function flying()
    return flown ~= nil and flown.started ~= nil and flown.started == acting_at
  end

  --[[ A mash is meant to send its action once (Kevin, 2026-12-01). Sudden
       Lunge, tapped on through its cast, was held and cast again as its
       recast came up 0.35s after the lock, and under Sekkanoki one tap of
       Entropy 0.06s after its start spent the TP its Cross Reaper was to
       have. So another press of what the bar last sent and the game took, at
       the same target, queues nothing until that action could go again:
       through its own lock, and through the RECAST_GRACE after it for as
       long as its recast runs, where it would have been waited on, gone as
       it was, or been sent to be refused. A press made after that goes, so
       a mash kept up still sends it again, a tap later than a held press
       would have. A spell's or an ability's pick made on seeing the cast
       finish is past all of this: swallowed_again takes it out.

       A weaponskill has no recast to wait on, only its TP. With the TP for
       another in hand when the lock ends - Sekkanoki takes 1000 of 2000 - a
       mash kept up through the lock sent Origin twice (Kevin's log,
       2026-12-01 23:40). So a weaponskill's mash is not sent again on the
       TP the first one left: not until that TP has been seen spent, as a
       mash that waits on its TP sees it, or the taps stop for MASH.gap
       (Kevin, 2026-12-02). Either frees it: see count_tap. And for
       MASH.tp_kept past the lock at most, the TP left being sometimes the
       player's to spend.

       Answers whether this is such a press, and what it would have waited
       on - or nothing more while the cast still runs. Nothing says a cast
       will finish, and one cut short is to go again as it always has, so a
       press made during it is held until it does: see landed. ]]
  local function repeats(record, target)
    if flown == nil or not same_press(flown, record, target) then
      return false
    end
    if flown.lock_until == nil then
      return true
    end
    local clock = now()
    if clock < flown.lock_until then
      return true, ("lock %.2fs"):format(flown.lock_until - clock)
    end
    local recast = deps.recast_left(record)
    if recast > 0 and clock < flown.lock_until + RECAST_GRACE then
      return true, ("recast %.2fs"):format(recast)
    end
    if record.type == "ws" and not flown.tp_free and clock < flown.lock_until + MASH.tp_kept then
      return true, "TP unspent"
    end
    return false
  end

  --[[ Counts a tap of the bar's - every one, whatever comes of it - and
       takes what it shows of the TP the bar's last action left: whether
       what is in hand after it is free to go on a repeat (`tp_free`, see
       repeats).

       A tap carries on a mash where the tap before it was of the same press
       at the same target, less than MASH.gap ago. One that carries on none,
       made past that action's lock, says the taps stopped - whatever comes
       of that press, so that where nothing does (out of range, a status)
       the taps behind it are sent as they always were. One made inside the
       lock says nothing: a mash from there on past the lock is the mash
       this keeps back.

       Otherwise the TP says: seen under what a weaponskill takes, what that
       action left has been spent. Any tap reads it, the TP being the
       player's, and one the client does not report is taken for spent, the
       game having the last word. ]]
  local function count_tap(record, target)
    local clock = now()
    local mashing = tapped ~= nil and same_press(tapped, record, target) and clock - tapped.at < MASH.gap
    tapped = { record = record, target = target, at = clock }
    if flown == nil or flown.tp_free then
      return
    end
    if not mashing and flown.lock_until ~= nil and clock >= flown.lock_until then
      flown.tp_free = true
      return
    end
    local player = deps.get_player()
    local vitals = type(player) == "table" and type(player.vitals) == "table" and player.vitals or nil
    local tp = vitals ~= nil and vitals.tp or nil
    if type(tp) ~= "number" or tp < WEAPONSKILL_TP then
      flown.tp_free = true
    end
  end

  --[[ A status in that list no weaponskill goes under: its id and its name.
       Whatever numbers key the list, since nobody has seen the client's own
       raw; a key that is no number is no slot, and a count is no status. ]]
  local function stopping_buff(buffs)
    if type(buffs) ~= "table" then
      return nil
    end
    for key, buff in pairs(buffs) do
      if type(key) == "number" and WEAPONSKILL_STOPPERS[buff] ~= nil then
        return buff, WEAPONSKILL_STOPPERS[buff]
      end
    end
    return nil
  end

  --[[ What debug says of the client's own list beside a status the packet
       named: nothing where an array walk reaches that status there, which is
       how every other reader of that list walks it. ]]
  local function client_note(buffs, id)
    if type(buffs) == "table" then
      for _, buff in ipairs(buffs) do
        if buff == id then
          return ""
        end
      end
      for key, buff in pairs(buffs) do
        if type(key) == "number" and buff == id then
          return " (in the client's list, where ipairs does not reach)"
        end
      end
    end
    return " (not in the client's list)"
  end

  --[[ What keeps a weaponskill from going, or nil. No packet leaves for one
       under its TP, so there is no answer to wait out, and held across one that
       spent the TP it cannot go (73 of 73 in Kevin's logs). The rest is what
       GearSwap aborts one on, each abort a line of chat. What the client does
       not report is left to the game. ]]
  local function what_stops(record)
    if record.type ~= "ws" then
      return nil
    end
    local player = deps.get_player()
    if type(player) ~= "table" then
      return nil
    end
    local vitals = type(player.vitals) == "table" and player.vitals or nil
    local tp = vitals ~= nil and vitals.tp or nil
    if type(tp) == "number" and tp < WEAPONSKILL_TP then
      return "no TP"
    end
    --[[ The 0x063's list once one has come, which is all GearSwap judges by,
         and the client's own before then. Stunned, the client's list never
         named the stun while GearSwap aborted eight presses on it (Kevin,
         2026-11-12), and debug says when the two disagree. ]]
    local id, name = stopping_buff(listed or player.buffs)
    if id ~= nil then
      return listed ~= nil and name .. client_note(player.buffs, id) or name
    end
    if vitals ~= nil and vitals.hp == 0 then
      return "dead"
    end
    if type(player.status) == "number" and not ACTING_STATUSES[player.status] then
      return "status " .. player.status
    end
    return nil
  end

  --[[ What the weaponskill range gate says of a press, or nil: the service's
       to judge (lib/actionbar/wsgate), which tells chat too. Asked last of
       what stops a weaponskill, so one under its TP or aimed at a corpse is
       never measured. `target` is the id the press was pinned to. ]]
  local function too_far(record, target)
    return deps.too_far ~= nil and deps.too_far(record, target) or nil
  end

  --[[ For debug alone: how far off a weaponskill's target is, as its packet
       leaves and where the game calls it too far away (Kevin, 2026-12-30).
       Twelve were lost to a target that changed in his log of 2026-12-28 to
       12-30, and nothing in it said how far off any of those mobs was. The
       two lines together say what a weaponskill lands from and fails from,
       which is what the range gate's number has to be set by. ]]
  local function note_distance(what, id)
    if self.mode() ~= "debug" or deps.distance == nil or id == nil or id == 0 then
      return
    end
    local yalms = deps.distance(id)
    if type(yalms) == "number" then
      note(("%s %s, %.2f yalms off"):format(what, tostring(id), yalms))
    end
  end

  local function lock_left()
    return running(lock_until) and lock_until - now() or 0
  end

  --[[ What this is busy with, in the words of a debug line, for the spell
       tier walk's: the lock and what it has left, a cast still running (no
       lock yet, so a recast is measured from now), a send nothing has
       answered, or nothing. ]]
  function self.doing()
    if running(lock_until) then
      return ("lock %.2fs"):format(lock_left())
    end
    if acting_until ~= nil then
      return "casting"
    end
    return running(sent_until) and "unanswered" or "free"
  end

  --[[ Whether the recast runs more than RECAST_GRACE past the lock. Only a lock
       counts: nothing says when a cast will end, though its lock is still to
       come. All 16 presses of Cure IV in its own lock went out on a recast that
       was over by +2.72, and the lock refused them. ]]
  local function outlasts_lock(recast)
    return recast > lock_left() + RECAST_GRACE
  end

  --[[ A press let through to the game on its recast. One the game takes,
       its recast being nearly up, is the bar's last press all the same,
       though no wait begins on it until its packet is seen leaving. ]]
  local function not_held_on_recast(name, record, target, taken)
    note(("not held: %s on recast %.2fs, lock %.2fs"):format(name, deps.recast_left(record), lock_left()))
    if taken then
      last = { record = record, target = target, at = now(), state = "awaited" }
    end
  end

  --[[ Busy, or holding a press whose recast runs past the lock. Read as idle
       there, a mash of the slot went out and could be accepted, and the held
       press then went into its cast. Asked of the recast itself, since a press
       can land between the lock's end and the next step. ]]
  local function engaged()
    return self.busy() or (held ~= nil and deps.recast_left(held.record) > 0)
  end

  --[[ Standing aside, with the last ASIDE_SECONDS of a lock all that is left
       of what is busy: see on_outgoing. Never in an interrupt's lock (Kevin,
       2026-11-27): four presses let go 1.70 to 1.85s into one, of 2.7, were
       refused twice and once never answered at all - a 10s stall, the press
       waiting 2s on that answer and GearSwap, waiting on it too, dropping the
       next and casting first - and started once, where every send after
       +2.23 has been accepted. Held, a press goes at the lock's end.

       Nor in the lock after a piece of gear's use (Kevin, 2026-12-13: "Hold
       to the lock's end"). The bar stands aside for nearly every one, a
       ring's use being no send of the queue's, and a mash let go from 1.7s
       into that lock would meet the game's refusal, as an Origin did 2.25s
       after an Echad Ring's finish. ]]
  local function yielding()
    if not aside or unyielding or acting_until ~= nil or running(sent_until) or not running(lock_until) then
      return false
    end
    return lock_until - now() <= ASIDE_SECONDS
  end

  --[[ Whether a press goes to the game on its recast rather than being held:
       one running more than RECAST_GRACE past the lock, which GearSwap
       cancels or the game refuses, or with nothing engaged one within
       NEAR_READY of ready, which the game takes. Neither counts as a send
       until its packet is seen leaving, the first being one that may never
       leave. Between the two, with nothing engaged, a press is held for its
       recast as one in a lock is: see free_to_go. The second answer is
       whether it is the one the game takes. ]]
  local function on_recast(record)
    local recast = deps.recast_left(record)
    if outlasts_lock(recast) then
      return true, false
    end
    local near = recast > 0 and recast <= NEAR_READY and not engaged()
    return near, near
  end

  --[[ Whether the spell tier walk passes a tier by for its recast: one
       running more than RECAST_GRACE past the lock, or running at all with
       nothing engaged. A press of such a tier would itself be held for a
       recast within RECAST_GRACE, or go as it is within NEAR_READY, but with
       nothing making the player wait a tier ready now beats a higher one a
       moment off (Kevin, 2026-11-25). Off, nothing is engaged, and the game
       refuses any recast running. ]]
  function self.refused_on_recast(record)
    local recast = deps.recast_left(record)
    return outlasts_lock(recast) or (recast > 0 and not engaged())
  end

  --- Whether a recast runs further past the lock than this waits one out,
  --- which is the walk's cue to step down. A spell nearer ready than that is
  --- never traded for a lower tier: it is waited for, in a lock or with
  --- nothing busy, or goes as it is within NEAR_READY of ready.
  function self.far_off(record)
    return outlasts_lock(deps.recast_left(record))
  end

  --[[ The spell tier walk, the action service's: the record and command to
       settle on in place of these, which are themselves where no lower tier
       stands in. Asked where a command is settled after its press - a
       cursor's at OK, a held one's at the release - with the id it is to be
       aimed at, and which of the two moments it is, for the walk's debug
       line. ]]
  local function lower(record, command, pinned, where)
    if deps.lower == nil then
      return record, command
    end
    return deps.lower(record, command, pinned, where)
  end

  local function forget()
    held, cursor, picked = nil, nil, nil
    flown = nil
    answered()
    ended()
    lock_until, finished_at, unyielding = nil, nil, false
    aside, bar_sent_at = false, nil
    fighting = nil
    -- Not a fresh table each time: this runs every frame while the queue is off.
    if next(fallen) ~= nil then
      fallen = {}
    end
  end

  --[[ `command` is the press as it was typed, and `target` the id it was
       pinned to, where it was pinned to one: see aimed. `again` marks a
       repeat of a cast still running, held only for as long as that cast may
       be cut short - and so never in the place of a press held for its own
       sake, which the cast's finish would otherwise lose with it. ]]
  local function hold(name, record, command, target, again)
    if again and held ~= nil and not held.again then
      note(("swallowed %s, a repeat (%s is held)"):format(name, held.name))
      return
    end
    note("hold " .. name .. (held ~= nil and ", replacing " .. held.name or ""))
    held = { name = name, record = record, command = command, target = target, at = now(), again = again or nil }
  end

  --- What is held, or nil. Introspection.
  function self.held()
    return held
  end

  --- Lets go of what is held. The lock is the player's and carries on.
  function self.drop(reason)
    if held ~= nil then
      note("dropped " .. held.name .. ": " .. reason)
      held = nil
    end
  end

  --[[ The game has taken the bar's last press, at `started` where it has a
       start. A press of it held by now is a repeat of what this begins: one
       is, where GearSwap put a buff in a weaponskill's place and a tap was
       held in that buff's lock. ]]
  local function taken_off(pressed, started)
    flown = { record = pressed.record, target = pressed.target, started = started }
    if held ~= nil and same_press(flown, held.record, held.target) then
      held.again = true
    end
  end

  --[[ The bar's last press has finished: a repeat is swallowed in the lock
       that begins here, and one held through the cast has nothing left to
       wait for. Where the game said so, a cursor raised from here on is a
       pick made on seeing it: see swallowed_again. Not where the finish was
       only `counted`, lag having lost its packet: nothing has been seen of
       the cast by then, and a pick made after the count stays a repeat. ]]
  local function landed(until_at, counted)
    flown.lock_until = until_at
    if not counted then
      flown.landed_at = now()
    end
    if held ~= nil and held.again then
      self.drop("a repeat of what went")
    end
  end

  -- It did not finish - cut short, out of reach, or over unseen - so nothing
  -- lets go of a press held as a repeat of it, which goes as any held press.
  local function grounded()
    flown = nil
  end

  --[[ Says a press that goes nowhere for being another of the bar's last:
       a repeat of what the game took, or one of what is still on its way.
       Answers whether it was, and whether it is a repeat all the same, to
       be held as one: see repeats. A pick of a kind in MASH.picks is no
       repeat where its cursor was `raised` after the game said the cast
       before it finished, and is judged as any other press. repeats names a
       wait only once that cast is over, and there is no such moment where
       its finish was only counted: see landed. ]]
  local function swallowed_again(name, record, target, raised)
    local again, waited = repeats(record, target)
    local landed_at = waited ~= nil and flown.landed_at or nil
    if raised ~= nil and landed_at ~= nil and raised > landed_at and MASH.picks[PACKET_KINDS[record.type]] then
      again, waited = false, nil
    end
    if waited ~= nil then
      note(("swallowed %s, a repeat (%s)"):format(name, waited))
      return true, again
    end
    if already_going(record, target) then
      note("swallowed " .. name .. ", already going")
      return true, again
    end
    return false, again
  end

  --- A moment that ended everything: the lock goes with what is held.
  function self.clear(reason)
    if held ~= nil or self.busy() then
      note("cleared: " .. reason)
    end
    forget()
    -- The list was the old zone's, life's, job's or character's: the client's
    -- own answers until the next 0x063.
    listed = nil
    -- And the cast times seen with it. A job change or another character can
    -- make them wrong, a zone or a death cannot: forgetting them there too
    -- bounds how long one slow cast is waited on.
    seen = {}
  end

  --[[ Whether a press goes now, as it is, rather than being held: off its
       recast, with nothing engaged or while this stands aside. On it, it
       could not go at a lock's end either, and GearSwap's recast check
       aborts it unseen, so with nothing engaged it is held for its recast
       as one in a lock is (on_recast has already let go the one that goes
       all the same). The second answer is whether it is the standing aside
       that lets it. ]]
  local function free_to_go(record)
    local ready = deps.recast_left(record) <= 0
    local aside_now = ready and yielding()
    return ready and (aside_now or not engaged()), aside_now
  end

  --[[ Sends a press on its way where it is free to go, and answers whether
       it was. What was held gives way to a press that goes: the lock can run
       out between two frames, with the release still owed. ]]
  local function goes_now(name, record, target)
    local free, aside_now = free_to_go(record)
    if not free then
      return false
    end
    if aside_now then
      note("not held: " .. name .. ", standing aside")
    end
    self.drop("replaced by " .. name)
    leaving(record, target)
    return true
  end

  --[[ Why a press went nowhere for want of a word for its target, with what
       <t> and <lastst> read: the two a cursor's pick is most often under.
       Those reads are debug's alone. ]]
  local function unnamed(target)
    if self.mode() ~= "debug" then
      return "nothing names its target"
    end
    local function under(word)
      local id = deps.target_id(word)
      return id ~= nil and tostring(id) or "none"
    end
    return ("nothing names %d (<t> %s, <lastst> %s)"):format(target, under("t"), under("lastst"))
  end

  --[[ What a press is sent as: its command as it stands where it was pinned
       to nothing, and otherwise under a word of the game's own that names its
       target now - the one it was typed with while that still does, another
       once it has moved on. Nil where no word names the target, which is a
       press with nowhere to go: an id in the word's place is GearSwap's alone
       to read, and without it the game answers one "A command error
       occurred" (Kevin, 2026-11-25). Debug says a word that is not the one
       typed. ]]
  local function aimed(name, record, command, target)
    if target == nil then
      return command
    end
    local sent, word = deps.aim(command, target)
    if sent ~= nil and word ~= tostring(record.target):lower() then
      note(("%s aimed at <%s>"):format(name, word))
    end
    return sent
  end

  --[[ A cursor slot is judged at OK, when the command is really sent. Nothing
       can be said of it at the press: its target does not exist yet, its recast
       may be up by then, and a lock may have begun, since GearSwap sends
       weaponskills of its own. So the same cursor opens over /ta, free or busy,
       because GearSwap acts on a /ma the moment OK sends it and nothing after
       that can stop it, where it ignores a /ta.

       With an arrow already up the token raises no new one, and the game answers
       it "You cannot perform that action on the selected sub-target". OK would
       then be counted as the arrow, the /ta would run and nothing would cast, so
       nothing is sent and the press only changes what OK will cast. Under an
       arrow this did not open nothing is sent either, and OK stays its owner's:
       sent as typed, the press was refused the same way, and the next OK this
       sent reached the game unparsed. UNVERIFIED: that GearSwap's st_flag, set
       for the refused token, is why. ]]
  local function open_cursor(record, command, name)
    local blocked = deps.blocked()
    if blocked ~= nil then
      note("not held: " .. name .. ", " .. blocked)
      return false
    end
    if deps.arrow_up() then
      if cursor == nil then
        note("swallowed " .. name .. ", another arrow is up")
        return true
      end
      note("cursor up, OK takes " .. name)
      cursor.record, cursor.command, cursor.name, cursor.at = record, command, name, now()
      return true
    end
    note("cursor " .. name .. " <" .. record.target .. ">")
    cursor = { record = record, command = command, name = name, numbers = 0, at = now() }
    return true, "input /ta <" .. record.target .. ">"
  end

  --- Whether a press of this opens a cursor here, to be judged at OK rather
  --- than now.
  function self.judged_at_ok(record)
    return self.enabled()
      and HELD_TYPES[record.type] == true
      and type(record.target) == "string"
      and CURSOR_TARGETS[record.target:lower()] == true
  end

  -- What press answers, for a queue that is on.
  local function take(record, command)
    if not HELD_TYPES[record.type] then
      return false
    end
    local name = record.action or record.type
    if self.judged_at_ok(record) then
      return open_cursor(record, command, name)
    end
    local holdable, target = true, nil
    if record.target ~= nil then
      holdable, target = deps.pin(command, record.target)
    end
    count_tap(record, target)
    local stop = what_stops(record) or at_the_fallen(record, target) or too_far(record, target)
    if stop ~= nil then
      note("swallowed " .. name .. ", " .. stop)
      return true
    end
    local swallowed, again = swallowed_again(name, record, target)
    if swallowed then
      return true
    end
    -- Asked first because it is no send until its packet is seen: a GearSwap
    -- filter may well cancel it, and nothing that follows should wait on that.
    local refused, taken = on_recast(record)
    if refused then
      not_held_on_recast(name, record, target, taken)
      return false
    end
    if goes_now(name, record, target) then
      return false
    end
    local blocked = deps.blocked()
    if blocked ~= nil then
      note("not held: " .. name .. ", " .. blocked)
      return false
    end
    if not holdable then
      note("not held: " .. name .. ", <" .. record.target .. "> cannot be pinned")
      return false
    end
    hold(name, record, command, target, again)
    return true
  end

  --[[ Debug's alone, and nothing acts on it: a press aimed at <t> with
       nothing under it, or with a mob there the game has said fell, and the
       status it was made in. Kevin was left engaged with no battle target
       through a Dynamis run, and no log could say whether the client still
       read engaged (2026-11-22); the last mob of a pull leaves the target on
       its corpse. on_status and the auto-target line in on_message are for
       the same question. A press aimed elsewhere says nothing, or every buff
       cast with nothing targeted would write a line. This read of <t> is
       debug's alone. ]]
  local function note_targetless(record)
    if type(record.target) ~= "string" or record.target:lower() ~= "t" then
      return
    end
    if self.mode() ~= "debug" then
      return
    end
    local id = deps.target_id("t")
    if id ~= nil and not dead(id) then
      return
    end
    local target = id == nil and "no target" or ("target %d fell %.2fs ago"):format(id, now() - fallen[id])
    local player = deps.get_player()
    local status = type(player) == "table" and player.status or nil
    note(
      ("%s for %s, status %s"):format(
        target,
        record.action or record.type,
        status ~= nil and tostring(status) or "unknown"
      )
    )
  end

  --[[ Debug's alone, and nothing acts on it: the mob the server has you
       fighting - the one a melee round of yours lands on, or the game calls
       out of range or out of sight - said each time it changes, with what
       the client holds under <t> beside it. Three times in one run Kevin
       was left engaged with no auto-target, and at one a press of his found
       <t> empty in the second his swing landed on a mob (2026-11-23).
       Whether the server had moved him there untold or he had switched by
       hand a moment later took three things no log had: this, the server's
       own target packet (on_target), and the targeting packets he sends
       himself (on_outgoing). One that comes `waiting`, with a send
       unanswered, may be that send's answer - nobody has watched a ranged
       attack refused - so it is said every time and says so, as the unlisted
       message it used to draw did. What was last said is forgotten wherever
       the target may have moved - a change of status, a targeting packet of
       his own, an auto-target, the server's target packet - and with debug
       off, so the first of these after any of them is always said: a swing
       back on the mob last named would otherwise read as no swing at all. ]]
  local function note_fighting(what, actor, id, waiting)
    if self.mode() ~= "debug" then
      fighting = nil
      return
    end
    if id == nil then
      return
    end
    local player = deps.get_player()
    if player == nil or actor ~= player.id then
      return
    end
    local line = what .. " " .. id
    if line == fighting and not waiting then
      return
    end
    fighting = line
    local under = deps.target_id("t")
    note(
      ("%s, <t> %s%s"):format(
        line,
        under ~= nil and tostring(under) or "none",
        waiting and " with the last send unanswered" .. since_finish() or ""
      )
    )
  end

  --- A change of the player's status, as the client reports it. What the
  --- server has you fighting is said afresh after one.
  function self.on_status(status)
    fighting = nil
    note("status " .. tostring(status))
  end

  --[[ A raw 0x058, the server setting a target: what an auto-target sends
       beside its message, by those who have read it (Shiva.Thorny, FFXIAH).
       Debug's alone, and nothing acts on it. Whose it is follows the target
       where that is not known to be yours. One an addon injected is said as
       injected, on the entry point's word: an assist press made while
       engaged injects its own (lib/actionbar/assist), and a line calling
       that the server's would be false. An addon does hear its own
       injection, flagged, 0.01s on (Kevin's log of 2026-12-21). The server
       sends one with nearly every auto-target, and in answer to most engages,
       switches and assists of your own (his run of 2026-11-24). ]]
  function self.on_target(data, injected)
    if self.mode() ~= "debug" or type(data) ~= "string" or #data < SET_TARGET_OFFSET + 3 then
      return
    end
    fighting = nil
    local whose = u32(data, SET_FOR_OFFSET)
    local player = deps.get_player()
    local yours = player ~= nil and whose == player.id
    local from = injected and "injected" or "server"
    note(("%s target %d%s"):format(from, u32(data, SET_TARGET_OFFSET), yours and "" or " for " .. whose))
  end

  --[[ A bar's press, with the command it resolved to. Answers whether it was
       taken: false sends it as it always was, and a second answer is what to
       send in its place. A press off its recast goes as it was with nothing
       busy and nothing held waiting on its recast, or while this stands aside
       (see on_outgoing), and what was held gives way to it. Any other press
       that is not held leaves one that is alone. ]]
  function self.press(record, command)
    if not self.enabled() then
      return false
    end
    note_targetless(record)
    local taken, instead = take(record, command)
    if not taken then
      -- The caller sends it, whatever its kind.
      bar_sent_at = now()
    end
    return taken, instead
  end

  --[[ A cursor's pick, judged as the press it stands for would be, now that
       its command is really sent - but for standing aside, which lets no
       pick go, and for the mash rule, which a spell's or an ability's pick
       is past where its cursor was raised after the cast before it finished.
       Answers what to send at once, or nil for one that was swallowed, held,
       or dropped for want of a word. ]]
  local function settle(open, target)
    local record, command = lower(open.record, open.command, target, "at OK")
    local name = record.action or record.type
    count_tap(record, target)
    local stop = what_stops(record) or at_the_fallen(record, target) or too_far(record, target)
    if stop ~= nil then
      note("swallowed " .. name .. ", " .. stop)
      return nil
    end
    local swallowed, again = swallowed_again(name, record, target, open.at)
    if swallowed then
      return nil
    end
    local refused, taken = on_recast(record)
    --[[ A pick is never let go for standing aside (Kevin, 2026-12-03: "Hold
         cursor OKs"). Let go, a press is refused and seen, which suits a
         mash, its next tap coming 0.2s on. A pick's next is a second cursor,
         2 to 3s by hand: six of six were refused there, each OK'd after a
         cast from the menu (his log, 2026-12-02). ]]
    local free, aside_now = free_to_go(record)
    if not refused and (aside_now or not free) then
      hold(name, record, command, target, again)
      return nil
    end
    local sent = aimed(name, record, command, target)
    if sent == nil then
      note("dropped " .. name .. ": " .. unnamed(target))
      return nil
    end
    if refused then
      not_held_on_recast(name, record, target, taken)
      bar_sent_at = now()
    else
      goes_now(name, record, target)
    end
    return sent
  end

  --[[ The outgoing text, for a cursor this opened. The game puts a cursor command
       back through here with a number for the token: the arrow's first id at once,
       which raises the arrow and must reach the game, then the chosen id on OK
       (Byrth; GearSwap's st_flag skips the first the same way). Answers true to
       keep the line from the game, so a /ta never moves your target, and a
       second answer is what to send now.

       The id is never sent on: only GearSwap reads one. The cast goes under a
       word that names the pick (see aimed), and the game takes a pick for
       <lastst> only once this has answered - in here it still names the pick
       before - so a pick no word names yet is judged on the next frame
       instead (seen in a live client with GearSwap on, 2026-11-25; UNVERIFIED
       with it off). ]]
  function self.on_text(text)
    if cursor == nil or type(text) ~= "string" then
      return false
    end
    local id = text:match("^/ta%a*%s+(%d+)%s*$")
    if id == nil then
      -- A token with no arrow up after ours means ours has gone, by ESC or
      -- otherwise, and the numbers to come are not ours. With one up the game
      -- refuses the token, and OK is still ours.
      if cursor.numbers > 0 and text:match("^/ta%a*%s+<") and not deps.arrow_up() then
        note("no OK for " .. cursor.name)
        cursor = nil
      end
      return false
    end
    cursor.numbers = cursor.numbers + 1
    if cursor.numbers < NUMBERS_AT_OK then
      note("arrow " .. id)
      return false
    end
    local open = cursor
    cursor = nil
    note("OK " .. open.name .. " at " .. id)
    local target = tonumber(id)
    if deps.aim(open.command, target) == nil then
      note(("nothing names %d yet"):format(target))
      picked = { open = open, target = target }
      return true
    end
    return true, settle(open, target)
  end

  --- A parsed 0x028.
  function self.on_action(act)
    if not self.enabled() or type(act) ~= "table" then
      return
    end
    -- What acts is alive, whatever fell under that id before. A cast cut short
    -- is no act: dying cuts one short.
    if act.actor_id ~= nil and act.param ~= INTERRUPT_PARAM then
      fallen[act.actor_id] = nil
    end
    if act.category == MELEE_ROUND then
      note_fighting("swing at", act.actor_id, first_target(act))
    end
    local started, finished = START_KINDS[act.category], FINISH_KINDS[act.category]
    if started == nil and finished == nil then
      return
    end
    local player = deps.get_player()
    if player == nil or act.actor_id ~= player.id then
      return
    end
    --[[ A spell finish with neither a cast running nor a spell gone out is not
         one. These came a melee round apart while Kevin was paralyzed, and sends
         straight after them were accepted, so nothing locks. One naming a spell
         that went out and is unanswered is that spell's: lag lost its start.
         One naming no spell is a paralysis round even with a cast running, where
         it would start the lock early (Kevin, 2026-11-08). ]]
    local awaited = sent_spell ~= nil and act.param == sent_spell and running(sent_until)
    --[[ Once a start's wait has locked, the bar is idle, and only a finish
         naming what it started is that start's. ]]
    local open = running(open_until) and (running(acting_until) or acting_id == nil or act.param == acting_id)
    --[[ The server answers a weaponskill that started and then cannot land -
         too far away, message 78 - with a spell finish naming no spell, the
         shape a paralysis round takes. Ignored, it held the bar for the
         start's whole wait and a lock on top (Kevin, 2026-11-10). Any message
         ends the start, a paralysis round's too: the weaponskill's own finish
         is a category 3, never ignored, so one that comes after all replaces
         the lock this one starts. UNVERIFIED: that the weaponskill's lock is
         the right length after a too-far. Kevin's runs bracket it between a
         send refused at +2.03 and one accepted at +2.57. ]]
    local ends_weaponskill = act.category == SPELL_FINISH
      and act.param == 0
      and acting_kind == "weaponskill"
      and running(acting_until)
    if act.category == SPELL_FINISH and (act.param == 0 or not open) and not awaited and not ends_weaponskill then
      local message = first_message(act)
      local why = not running(open_until) and "with no cast running"
        or act.param == 0 and "naming no spell"
        or "naming another spell"
      note("ignored a finish " .. why .. (message ~= nil and ", message " .. message or ""))
      -- A weaponskill's too-far answer can come with no start seen at all:
      -- two of twelve in Kevin's log of 2026-12-28 to 12-30.
      if message == FIGHTING_MESSAGES.too_far then
        note_distance("too far away:", first_target(act))
      end
      return
    end
    -- One of the bar's own was accepted: the turn it stood aside for has come.
    if aside and sent_ours and unanswered() then
      aside = false
      note("no longer standing aside: the bar's own went")
    end
    local starting = started ~= nil and act.param ~= INTERRUPT_PARAM
    -- Asked before the answer forgets it: whether this is the bar's last press.
    local pressed = nil
    if starting then
      pressed = answers_last(started, first_action(act).param)
    elseif finished ~= nil then
      pressed = answers_last(finished, act.param)
    end
    --[[ Another action's start or finish is no answer to the press. Where
         its own packet has left, that answer is still due; where it has
         not, the press is passed over, and its own send may yet come. ]]
    local stays = nil
    if pressed == nil and (starting or finished ~= nil) and last ~= nil and last.state == "awaited" then
      stays = running(last.left_until) and "awaited" or "passed"
    end
    answered()
    if stays ~= nil then
      last.state = stays
    end
    if starting then
      note("start " .. started .. since_finish())
      local at = now()
      local id = first_action(act).param
      local wait, went_by = finish_backstop(deps, started, act, id ~= nil and seen[id] or nil)
      acting_at = at
      acting_until = at + wait
      acting_seen = went_by
      open_until = at + FINISH_BACKSTOP
      acting_kind = started
      acting_id = id
      acting_target = first_target(act)
      lock_until, unyielding = nil, false
      -- Any start says the last cast of the bar's own is over, however it ended.
      if flown ~= nil and flown.lock_until == nil then
        grounded()
      end
      if pressed ~= nil then
        taken_off(pressed, at)
      end
      return
    end
    --[[ Asked before that start is forgotten: whether the open start is the
         one the bar's last press began, and whether this is that cast's own
         end. A start whose finish never came stays open for one, and neither
         an ability's finish, which has no start of its own, nor the finish
         of another spell is it. ]]
    local began = flying()
    local same_spell = finished ~= "spell" or acting_id == nil or act.param == acting_id
    local own = began and (ends_weaponskill or ((finished or started) == acting_kind and same_spell))
    local lock, gear
    if ends_weaponskill then
      lock = self.lock("weaponskill")
      local message = first_message(act)
      note(
        ("finish weaponskill naming no spell%s, lock %.2fs"):format(
          message ~= nil and ", message " .. message or "",
          lock
        )
      )
      if message == FIGHTING_MESSAGES.too_far then
        note_distance("too far away:", first_target(act) or acting_target)
      end
    else
      lock, gear = lock_after(finished or "interrupted", act.param)
      note(("%s, lock %.2fs"):format(finished ~= nil and "finish " .. finished or "interrupted " .. started, lock))
      if finished == "spell" then
        learn_cast_time(act)
      end
    end
    ended()
    finished_at = now()
    lock_until = finished_at + lock
    unyielding = finished == nil or gear == true
    local went = finished ~= nil and not ends_weaponskill
    if own and went then
      landed(lock_until)
    elseif own or (began and flown.lock_until == nil) then
      -- Cut short, out of reach, or closed while it cast by a finish that is
      -- not its own: the cast is over either way.
      grounded()
    end
    if not own and pressed ~= nil and went then
      -- One with no start to it: an ability, or a spell whose start lag lost.
      taken_off(pressed, nil)
      landed(lock_until)
    end
  end

  --- A raw 0x029. A refusal ends the wait for an answer and nothing else: if
  --- a lock is what refused it, that lock is still running.
  function self.on_message(data)
    if not self.enabled() or type(data) ~= "string" or #data < MESSAGE_OFFSET + 1 then
      return
    end
    local message = u16(data, MESSAGE_OFFSET) % 32768
    if DEATHS[message] then
      local id = u32(data, ABOUT_OFFSET)
      fell(id)
      note(("fell %d, message %d"):format(id, message))
      return
    end
    if message == AUTO_TARGET then
      local player = deps.get_player()
      if player ~= nil and u32(data, ACTOR_OFFSET) == player.id then
        fighting = nil
        note(("auto-target %d"):format(u32(data, ABOUT_OFFSET)))
      end
      return
    end
    local fighting_word = FIGHTING_MESSAGES[message]
    if fighting_word ~= nil then
      note_fighting(fighting_word, u32(data, ACTOR_OFFSET), u32(data, ABOUT_OFFSET), unanswered())
      return
    end
    local refusal = REFUSALS[message]
    if not refusal and not unanswered() then
      return
    end
    local player = deps.get_player()
    if player == nil or u32(data, ACTOR_OFFSET) ~= player.id then
      return
    end
    if not refusal then
      -- Named for a log to show a refusal the list above is missing.
      note(("unlisted message %d with the last send unanswered%s"):format(message, since_finish()))
      return
    end
    note("refused, message " .. message .. since_finish())
    answered()
  end

  --- The entry point's one parse of a 0x063, whether the queue is on or not:
  --- its ninth order lists the buffs on you, and the list must be the current
  --- one when it is switched on. nil when the parse failed.
  function self.on_update(parsed)
    if type(parsed) ~= "table" or parsed.Order ~= BUFFS_ORDER or type(parsed["Buffs 1"]) ~= "number" then
      return
    end
    local buffs = {}
    for slot = 1, BUFF_SLOTS do
      buffs[slot] = parsed["Buffs " .. slot]
    end
    listed = buffs
  end

  --[[ A raw 0x053. The server answers a Trust cast it refuses ("You have called
       forth your maximum number of alter egos") with one of these and no
       0x029, and waited out as unanswered each held the bar 2.4s, ten times in
       one of Kevin's runs (2026-11-12). The Trust refusals end the wait for
       whatever spell went out and is unanswered, Trust or not, as GearSwap's
       handler takes its four for its newest command; and no other wait, so one
       arriving late frees neither a weaponskill's nor a press still on its way
       out. Debug names any other that comes while a send is unanswered.
       UNVERIFIED in a live client. ]]
  function self.on_system_message(data)
    if not self.enabled() or type(data) ~= "string" or #data < SYSTEM_MESSAGE_OFFSET + 1 then
      return
    end
    local message = u16(data, SYSTEM_MESSAGE_OFFSET)
    if TRUST_REFUSALS[message] then
      local waiting = sent_spell ~= nil and running(sent_until)
      note(
        ("refused, system message %d (param %d)%s%s"):format(
          message,
          u32(data, SYSTEM_PARAM_OFFSET),
          since_finish(),
          waiting and "" or ", no spell was waiting"
        )
      )
      if waiting then
        answered()
      end
      return
    end
    if unanswered() then
      note(
        ("system message %d (param %d) with the last send unanswered%s"):format(
          message,
          u32(data, SYSTEM_PARAM_OFFSET),
          since_finish()
        )
      )
    end
  end

  --- A raw outgoing packet, whoever sent it: a bar, a macro, GearSwap.
  function self.on_outgoing(id, data)
    if (id ~= ACTION_OUT and id ~= ITEM_OUT) or not self.enabled() then
      return
    end
    local kind, name, action = "item", "", 0
    if id == ACTION_OUT then
      if type(data) ~= "string" or #data < CATEGORY_OFFSET + 1 then
        return
      end
      local category = u16(data, CATEGORY_OFFSET)
      local targeting = TARGETING_OUT[category]
      if targeting ~= nil then
        -- No action, so nothing waits on it and nothing stands aside for it:
        -- said for debug to tell a target the player moved from one the
        -- server did (see note_fighting).
        local whom = u32(data, TARGET_OFFSET)
        fighting = nil
        note("out " .. targeting .. (whom ~= 0 and " " .. whom or ""))
        return
      end
      kind = OUTGOING_KINDS[category]
      if kind == nil then
        return
      end
      action = #data > PARAM_OFFSET and u16(data, PARAM_OFFSET) or 0
      if action ~= 0 then
        name = " " .. tostring(deps.name_of(kind, action) or action)
      end
    end
    note("out " .. kind .. name .. since_finish())
    if kind == "weaponskill" then
      note_distance("weaponskill at", u32(data, TARGET_OFFSET))
    end
    --[[ Standing aside (Kevin, 2026-11-22). GearSwap casting on its own sends
         a hair ahead of every release, and a mashed weaponskill sat held
         behind one automatic cast after another. It holds its own casts back
         for a command it has seen, and a held press is one it never sees. So
         from a packet the bar did not send until one of the bar's own is
         accepted, or nothing is busy, a press made in a lock's last second
         goes as it is: refused, as before the queue, but seen - except in an
         interrupt's lock or a piece of gear's, where it is held to the end
         (see yielding). A press made
         sooner is held as ever: in the cast, or with a send unanswered, it
         could only be refused, and GearSwap takes that refusal for the end of
         the cast it is in. A macro's packet stands the bar aside as much, with
         nothing gained. UNVERIFIED in a live client. ]]
    sent_ours = bar_sent_at ~= nil and now() - bar_sent_at < OWN_SECONDS
    if not sent_ours and not aside then
      aside = true
      note("standing aside for " .. kind .. name)
    end
    --[[ A spell is answered by its start, which lag can lose while its finish
         still comes, so it may go unanswered for as long as it casts. A spell
         the server drops unanswered holds the bar as long, not 2s. ]]
    local wait = ANSWER_BACKSTOP
    local seconds = kind == "spell" and cast_seconds(deps, "spell", action) or nil
    if seconds ~= nil then
      wait = math.max(wait, seconds + SPELL_SLACK)
    end
    sent_until, sent_left = now() + wait, true
    sent_spell = kind == "spell" and action ~= 0 and action or nil
    local whom = id == ACTION_OUT and u32(data, TARGET_OFFSET) or nil
    sent_target = lost_on_a_corpse(kind, whom) and { id = whom, kind = kind, left_at = now() } or nil
    --[[ The bar's last press seen leaving: its answer is its own for as long
         as this one is waited on. By its own send, or by GearSwap's a moment
         after. Kevin's puts a buff in a weaponskill's place and sends the
         weaponskill itself a second later (see OWN_SECONDS) - before the
         buff's finish has come, or after it has passed the press over - and
         its lock on other weaponskill presses ends with that weaponskill, so
         a tap held through it would go again. ]]
    local own = of_last(kind, action ~= 0 and action or nil) and last.state ~= nil
    if own and now() - last.at < OWN_SECONDS then
      last.state, last.left_until = "awaited", sent_until
    end
  end

  --[[ Whether the action `sent_until` waits on will get no answer, its target
       dead. A weaponskill's is, by any death still remembered. A spell's only
       by one the game reported less than CORPSE_SECONDS before the spell left,
       since a press made ahead of that word leaves after it, or less than
       ANSWER_BACKSTOP after. A monster under an older death may be up again
       under its id - an NM popped again, a pet called again - and is
       answered: freed at once, the bar would send the next tap into a cast
       that is starting. And a spell still unanswered that long after it left
       has most likely started, its start lost to lag, which a spell alone is
       waited on for: the game interrupts that cast itself, and freed at the
       death the bar would send a held press ahead of the interrupt. ]]
  local function unanswerable()
    if sent_target == nil or not unanswered() or not dead(sent_target.id) then
      return false
    end
    if sent_target.kind ~= "spell" then
      return true
    end
    local fell_at, left_at = fallen[sent_target.id], sent_target.left_at
    return fell_at > left_at - CORPSE_SECONDS and fell_at < left_at + ANSWER_BACKSTOP
  end

  --[[ A weaponskill whose target has died gets nothing more. Sent as the mob
       died it is never answered, and started it is never finished, its TP
       kept: thirteen in one of Kevin's runs (2026-11-11), each 2s or 3.6s of a
       dead bar. A spell sent at a monster that is dead, or that dies before
       the cast begins, was never answered either, four times of four in two
       runs, and held the bar its cast time (Kevin, 2026-12-11), so its wait
       for an answer ends at the death too (see unanswerable). No further for
       a spell: one that has started and is cut short has its interrupt.

       One never answered locks nothing: the next weaponskill went 0.19 to
       0.48s later and started, three times of three (Kevin, 2026-11-17). One
       that had started locks as if it had finished: twice in that run the
       bar was freed at the death, and the next weaponskill went unanswered
       0.88s after the one start and was refused 2.45s after the other, while
       one sent 2.95s after a start was accepted. So the death is taken for
       the finish, and no sooner than a beat after the start, where the
       server would have finished it. The word of a death can trail that, so
       this may hold a few tenths longer than the game does. UNVERIFIED: that
       it never holds shorter. Two samples, and a beat after the start is not
       a packet. ]]
  local function target_died()
    if unanswerable() then
      answered()
      note("the target died, no answer to come")
    end
    if acting_kind == "weaponskill" and running(acting_until) and dead(acting_target) then
      local lock = self.lock("weaponskill")
      finished_at = math.max(fallen[acting_target], acting_at + WEAPONSKILL_BEAT)
      if flying() then
        grounded()
      end
      ended()
      lock_until, unyielding = finished_at + lock, false
      note(("the target died, no finish to come, lock %.2fs"):format(lock))
    end
  end

  local function expire()
    local clock = now()
    target_died()
    if sent_until ~= nil and clock >= sent_until then
      local line = "nothing went out for the last press"
      if sent_left then
        -- With who it left for, where a death could have ended the wait, to
        -- set beside the deaths debug names.
        line = "no answer to the last send"
        if sent_target ~= nil then
          line = ("%s, a %s at %d"):format(line, sent_target.kind, sent_target.id)
        end
      end
      answered()
      note(line)
    end
    if open_until ~= nil and clock >= open_until then
      local waiting = acting_until ~= nil
      if flying() then
        grounded()
      end
      ended()
      if waiting then
        note("no finish for the last start")
        self.drop("no finish for the last start")
      end
    end
    if acting_until ~= nil and clock >= acting_until then
      local lock, gear = lock_after(acting_kind, acting_id)
      local went_by = acting_seen ~= nil and (", going by the %.2fs seen"):format(acting_seen) or ""
      note(("no finish yet for the last start, lock %.2fs%s"):format(lock, went_by))
      finished_at, acting_until = acting_until, nil
      lock_until, unyielding = finished_at + lock, gear
      -- The wait's end is taken for the finish, here as everywhere but for a
      -- pick made after it: see landed.
      if flying() then
        landed(lock_until, true)
      end
    end
    if lock_until ~= nil and clock >= lock_until then
      lock_until = nil
      note("lock over")
    end
    -- Never with its arrow up: its OK is still to come, and with no cursor to
    -- catch it the /ta would move your target.
    if cursor ~= nil and clock - cursor.at >= FINISH_BACKSTOP and not deps.arrow_up() then
      note("no OK for " .. cursor.name)
      cursor = nil
    end
    --[[ The arrow's number comes back within a frame or two of the token. One
         that has not come by now never will: the token raised no arrow, and
         the next numbers through here are another cursor's, whose OK this
         would take and cast its own spell at. Not counted off a second token,
         since another addon may send this one's own line through twice. ]]
    if cursor ~= nil and cursor.numbers == 0 and clock - cursor.at >= ARROW_BACKSTOP and not deps.arrow_up() then
      note("no arrow for " .. cursor.name)
      cursor = nil
    end
  end

  --[[ Ends the waits that are over, ahead of the frame's step, for the action
       service: it judges a warmed-up piece's use before the step, where a
       wait a death has ended still read as busy and one that had run out
       lost its line to the use's own. The step ends them again, to no
       effect. ]]
  function self.expire()
    if self.enabled() then
      expire()
    end
  end

  --[[ Once per frame. Answers the command to send, or nil, and a release has
       only this one chance: what the game makes of it is the game's. ]]
  function self.step()
    if not self.enabled() then
      forget()
      return nil
    end
    expire()
    if aside and not self.busy() then
      aside = false
      note("no longer standing aside: nothing is busy")
    end
    if picked ~= nil then
      local pick = picked
      picked = nil
      local sent = settle(pick.open, pick.target)
      if sent ~= nil then
        return sent
      end
    end
    if held == nil then
      return nil
    end
    local blocked = deps.blocked()
    if blocked ~= nil then
      self.drop(blocked)
      return nil
    end
    if now() - held.at >= FINISH_BACKSTOP then
      self.drop("held too long")
      return nil
    end
    if self.busy() then
      return nil
    end
    local recast = deps.recast_left(held.record)
    if recast > RECAST_GRACE then
      -- A lower tier stands in where the walk has one, and waits out its own
      -- recast below as any held press does.
      local record, command = lower(held.record, held.command, held.target, "at the release")
      if record ~= held.record then
        held.record, held.command, held.name, held.waiting = record, command, record.action or record.type, nil
        recast = deps.recast_left(record)
      end
    end
    if recast > RECAST_GRACE then
      self.drop(("on recast %.2fs"):format(recast))
      return nil
    end
    if recast > 0 then
      if not held.waiting then
        held.waiting = true
        note(("%s waits %.2fs on its recast"):format(held.name, recast))
      end
      return nil
    end
    local stop = what_stops(held.record)
    if stop ~= nil then
      self.drop(stop)
      return nil
    end
    if at_a_corpse(held) then
      self.drop("the target died")
      return nil
    end
    local far = too_far(held.record, held.target)
    if far ~= nil then
      self.drop(far)
      return nil
    end
    local sent = aimed(held.name, held.record, held.command, held.target)
    if sent == nil then
      self.drop(unnamed(held.target))
      return nil
    end
    local release = held
    held = nil
    note(("release %s after %.2fs"):format(release.name, now() - release.at))
    leaving(release.record, release.target)
    return sent
  end

  return self
end

return new
