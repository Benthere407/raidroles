--[[
raidroles - the raid: the leader's session, the member's side, and the chat protocol between them.

Everything travels in ordinary chat, so it needs no server support and players without the
addon can still read it. Lines carry a tag the addon reads: [RR:KIND:field:field...] text.

    channel (party/alliance, linkshell or linkshell 2) - from the leader
      [RR:POLL:<id>:<leader>]  Raid check ...                     everyone: send me your jobs
      [RR:POST:<id>:<leader>]  Assignments: ...                a fresh set of assignments follows
      [RR:ASG:<id>:<p>] Label: Name JOB/SUB, Name JOB, ...        party p (continued as <p>+)
      [RR:ASG:<id>:4] Standby: Name JOB/SUB, ...                   the standby party (party 4), in order
      [RR:ASG:<id>:5] Outside Heal: Name JOB/SUB, ...              healers outside the alliance (party 5)
      [RR:ASG:<id>:6] Outside Add: Name JOB/SUB, ...               a group outside the alliance (party 6, 1.4.0)
      [RR:UNA:<id>] Unassigned: Name, Name, ...                    registered, no role (continued as :+)
      [RR:ZRG:<id>:<leader>:H] Zerg: ...                           a zerg plan follows (bards and corsairs rotate)
      [RR:ZRG:<id>:<leader>:B1] Name sings A + B; P1>P2>P3; then stays|leaves      bard 1 (B2, B3; C1-C3 roll)
    tells - member to leader
      [RR:REG:<id>:<name>:<i>/<n>] WHM.B/SCH/RDM BLM/WHM           my jobs, best first: .B/.G/.T gear (BIS, GOOD,
                                                                   TEMU), then up to 5 subjobs; part i of n
                                                                   (1.4.1: ...:v<version>:<other> = my main / alt,
                                                                   to be put in the same party; empty = none)
      [RR:ACK:<id>:<name>] Ready ...                               I have seen my assignment
    tells - leader to member
      [RR:GOT:<id>:<name>:<got>/<n>:<missing>] ...                 I got <got> of your <n> REG tells (missing: '2.3')
      [RR:POLL:...] (a nudge: the same as the channel's)
      [RR:YOU:<id>:<p>:<job>:<sub>] ...                            your assignment
      [RR:STB:<id>:<n>:<job>:<sub>] ...                            you are on standby, number n, on job/sub
      [RR:OUT:<id>] ...                                            you were taken off the board after the post (1.4.0)
      [RR:LDR:<id>:<p>:<leader>] ...                               party p's leader is <leader>: to the leader, who
                                                                   to invite ("invite A, B, C"); to the rest, that
                                                                   <leader> will invite them (1.4.0)
    tells - players without the addon, to the leader (the chat bot)
      !rr WHM/SCH BLM/WHM register        !rr      what is my assignment?        !rr help

Compatibility: people in one raid run different copies of the addon, so every change must keep
older copies working, both ways (an old leader with new members, a new leader with old members):
  1. Never rename or remove a KIND, and never change what an existing field means or where it is.
  2. Add information only as new fields at the END of a tag (older copies ignore extra fields),
     e.g. the version: [RR:REG:<id>:<name>:<i>/<n>:v<version>] and [RR:ACK:<id>:<name>:v<version>].
  3. A new feature gets a new KIND (older copies ignore KINDs they do not know: they see plain chat).
  4. Read every field as optional (a default when it is missing); ignore anything not understood.
     The bodies the addon reads (REG jobs, ASG/UNA lists, ZRG parts) keep their format: only add to them
     in ways the old patterns still read.
  5. Members send their version, so the leader knows who is older (Roll Call shows it) and can fall back
     for them - e.g. a tell, which every copy and players without the addon understand.
  6. Saved files only gain keys (store.lua fills in defaults for missing ones); never rename a key.
  7. A broken or unexpected line must never stop the addon: raid.on_text runs inside pcall.
--]]

require('common');
local chat   = require('chat');
local data   = require('data');
local store  = require('store');
local solver = require('solver');
local search = require('search');

local raid = {};

raid.pending = nil;     -- member: a raid check waiting for the player's answer { id, leader, fight, join }
raid.events  = {};      -- callbacks set by the UI: on_assigned(), on_poll()

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------
local function say(msg)   print(chat.header('raidroles'):append(chat.message(msg))); end

--- A line in the chat log in the game's tell colours, so tell traffic looks like tells:
--- incoming (12: 'Name>> ...') or outgoing (4: '>>Name : ...'). Only this player sees it.
local function tell_note(incoming, name, text)
    local line = incoming and ('%s>> %s'):format(name, text) or ('>>%s : %s'):format(name, text);
    local ok = pcall(function() AshitaCore:GetChatManager():AddChatMessage(incoming and 12 or 4, false, line); end);
    if not ok then say(line); end
end
raid.tell_note = tell_note;
local function warn(msg)  print(chat.header('raidroles'):append(chat.error(msg))); end
raid.say, raid.warn = say, warn;

local function cap(name)
    name = tostring(name or ''):gsub('[^%a]', '');
    if name == '' then return ''; end
    return name:sub(1, 1):upper() .. name:sub(2):lower();
end
raid.cap = cap;

-- Text that goes inside a tag: no ':', '[', ']', ',' and short.
local function clean(s, n)
    s = tostring(s or ''):gsub('[%[%]:,|]', ' '):gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '');
    return s:sub(1, n or 36);
end
raid.clean = clean;

local function new_id()
    local a = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    local s = '';
    for _ = 1, 3 do
        local i = math.random(1, #a);
        s = s .. a:sub(i, i);
    end
    return s;
end

function raid.my_name()
    local ok, n = pcall(function()
        return AshitaCore:GetMemoryManager():GetParty():GetMemberName(0);
    end);
    if ok and n and n ~= '' then return cap(n); end
    return nil;
end

function raid.my_job()
    local ok, j = pcall(function()
        return AshitaCore:GetMemoryManager():GetPlayer():GetMainJob();
    end);
    return ok and data.JOBS[j or 0] or nil;
end

function raid.my_sub()
    local ok, j = pcall(function()
        return AshitaCore:GetMemoryManager():GetPlayer():GetSubJob();
    end);
    return ok and data.JOBS[j or 0] or nil;
end

--- The alliance as the client sees it: { [name] = { job, block, idx } } and the count.
--- block: 1 = your own party, 2 and 3 the other parties of the alliance.
function raid.alliance()
    local out, n = {}, 0;
    pcall(function()
        local party = AshitaCore:GetMemoryManager():GetParty();
        for i = 0, 17 do
            -- players only: Trusts (and other NPCs) have server ids from 0x01000000 up
            if party:GetMemberIsActive(i) == 1 and (party:GetMemberServerId(i) or 0) < 0x01000000 then
                local name = cap(party:GetMemberName(i));
                if name ~= '' then
                    out[name] = { job = data.JOBS[party:GetMemberMainJob(i) or 0], sub = data.JOBS[party:GetMemberSubJob(i) or 0], block = math.floor(i / 6) + 1, idx = i };
                    n = n + 1;
                end
            end
        end
    end);
    return out, n;
end

function raid.in_alliance()
    local a = raid.alliance();
    for _, m in pairs(a) do if m.block > 1 then return true; end end
    return false;
end

--------------------------------------------------------------------------------
-- Sending: a queue, one line every cfg.delay seconds (the game drops chat sent too fast)
--------------------------------------------------------------------------------
local queue, next_send = {}, 0;

local function send(line)
    queue[#queue + 1] = line;
end

function raid.queue_size() return #queue; end
function raid.clear_queue() queue = {}; end
function raid.queued() return queue; end
--- Queues one chat command (e.g. '/p hello') to go out through the same queue (pops.lua uses it).
function raid.send_line(line) send(line); end

local CHANNEL_CMD = { p = '/p', l = '/l', l2 = '/l2' };
local CHANNEL_NAME = { p = 'party / alliance chat', l = 'linkshell', l2 = 'linkshell 2' };
raid.CHANNEL_NAME = CHANNEL_NAME;

local function to_channel(text)
    local cfg = store.me.cfg;
    send((CHANNEL_CMD[cfg.channel] or '/p') .. ' ' .. text);
end

local function tell(name, text)
    send(('/tell %s %s'):format(name, text));
end

-- The game refuses chat sent less than ~1.5s apart ("...A command error occurred.") and the line
-- is lost (tested live: 1.0s lost 8 of 20). So the gap is at least MIN_GAP, and a refused line is
-- put back at the front of the queue and sent again after a longer pause.
local MIN_GAP = 1.5;
local last_line, last_at, retries = nil, -100, 0;

-- Member: the sign-up being sent, until the leader confirms it ([RR:GOT]).
--   { leader (nil after a party post: any leader's GOT counts), id, n = tells, sent, jobs,
--     state = 'sending' | 'waiting' | 'done' | 'partial' | 'missed' | 'timeout', got, missing, resent, until }
local await = nil;
local CONFIRM_WAIT = 20;   -- seconds to wait for the leader's GOT after the last tell went out
function raid.send_status() return await; end
local function await_event()
    if raid.events.on_send_status then pcall(raid.events.on_send_status, await); end
end

--- Every frame: count the sign-up tells as they go out, and give up waiting after CONFIRM_WAIT.
local function check_await(now, line)
    local a = await;
    if a == nil then return; end
    if line and a.state == 'sending' and line:find('[RR:REG:', 1, true) then
        local to = line:match('^/tell (%S+) ');
        if (a.leader and to and cap(to) == a.leader) or (a.leader == nil and to == nil) then
            a.sent = a.sent + 1;
            if a.sent >= a.n then a.state, a.until_ = 'waiting', now + CONFIRM_WAIT; end
            await_event();
        end
    end
    if a.state == 'waiting' and now > (a.until_ or 0) then
        a.state = 'timeout';
        warn(('No confirmation from %s: the tells went out, but their addon did not answer. Their raid board may be closed, or they run Raid Roles older than 1.4.0 (which does not confirm).')
            :format(a.leader or 'a leader'));
        await_event();
    end
end
local last_tell = nil;   -- { name, at, batch }: the last tell the queue sent

-- Leader: a batch of tells being tracked (the raid check's tells; the assignment tells of a post).
-- Their chat echoes are hidden; a tell the game says was not received is sent once more after the
-- whole batch, then one line says how it went.
--   { label, kinds = { POLL = true }, set = { Name = true }, order, n, lines = { Name = { line, ... } },
--     missed = { Name = true }, first, retried, last_at }
local batch = nil;
local BATCH_SETTLE = 4;   -- seconds after the last tell before reporting (time for "not received")

local function batch_line(q, l)
    local to, kind = l:match('^/tell (%S+) %[RR:(%u+):');
    if to and q.kinds[kind] and q.set[cap(to)] then return cap(to); end
    return nil;
end

--- Starts tracking the tells of these kinds already in the queue. Returns people, tells.
local function start_batch(label, kinds)
    local q = { label = label, kinds = kinds, set = {}, order = {}, lines = {}, missed = {}, last_at = os.clock() };
    local tells = 0;
    for _, l in ipairs(queue) do
        local to, kind = l:match('^/tell (%S+) %[RR:(%u+):');
        if to and kinds[kind] then
            to = cap(to);
            if not q.set[to] then q.set[to] = true; q.order[#q.order + 1] = to; q.lines[to] = {}; end
            table.insert(q.lines[to], l);
            tells = tells + 1;
        end
    end
    q.n = #q.order;
    if q.n == 0 then return 0, 0; end
    batch = q;
    return q.n, tells;
end

local function check_batch(now)
    local q = batch;
    if q == nil then return; end
    for _, l in ipairs(queue) do if batch_line(q, l) then return; end end   -- still going out
    if now - (q.last_at or now) < BATCH_SETTLE then return; end
    local missed = {};
    for _, n in ipairs(q.order) do if q.missed[n] then missed[#missed + 1] = n; end end
    if #missed > 0 and not q.retried then
        q.retried, q.first, q.missed, q.last_at = true, missed, {}, now;
        say(('%s: %d of %d received. Sending once more to %s.'):format(q.label, q.n - #missed, q.n, table.concat(missed, ', ')));
        for _, n in ipairs(missed) do for _, l in ipairs(q.lines[n]) do send(l); end end
        return;
    end
    batch = nil;
    -- got it on the second try: not "not received" on the board any more
    local r = raid.get();
    for _, n in ipairs(q.first or {}) do
        local m = r and r.roster[n];
        if m and not q.missed[n] then m.missed = nil; end
    end
    if r then store.save(); end
    if #missed == 0 then
        if q.first then
            say(('%s: all %d received (%s on the second try).'):format(q.label, q.n, table.concat(q.first, ', ')));
        else
            say(('%s: all %d received.'):format(q.label, q.n));
        end
    else
        warn(('%s: %d of %d received. Not received, even sent twice (offline or zoning): %s.')
            :format(q.label, q.n - #missed, q.n, table.concat(missed, ', ')));
    end
end
raid.MIN_GAP = MIN_GAP;

function raid.tick()
    local now = os.clock();
    check_await(now, nil);
    check_batch(now);
    if #queue == 0 then return; end
    if now < next_send then return; end
    if last_line ~= nil then retries = 0; end   -- the previous line went through
    local line = table.remove(queue, 1);
    pcall(function() AshitaCore:GetChatManager():QueueCommand(1, line); end);
    last_line, last_at = line, now;
    local to = line:match('^/tell (%S+) ');
    local in_batch = batch ~= nil and batch_line(batch, line) ~= nil;
    if in_batch then batch.last_at = now; end
    if to then last_tell = { name = cap(to), at = now, batch = in_batch and batch or nil }; end
    check_await(now, line);
    next_send = now + math.max(MIN_GAP, tonumber(store.me and store.me.cfg.delay) or 2.5);
end

--- The game said our last tell was not received (offline or zoning): flag that member for the leader.
local function tell_missed()
    local t = last_tell;
    if t == nil or os.clock() - t.at > 5 then return; end
    last_tell = nil;
    local r = raid.get();
    local m = r and r.roster[t.name];
    if m then m.missed = true; store.save(); end
    if t.batch and t.batch == batch then batch.missed[t.name] = true; return true; end   -- reported after the batch
    if await and await.leader == t.name and (await.state == 'sending' or await.state == 'waiting') then
        await.state = 'missed';
        for k = #queue, 1, -1 do   -- the rest of the sign-up would bounce too
            local to = queue[k]:match('^/tell (%S+) %[RR:REG:');
            if to and cap(to) == t.name then table.remove(queue, k); end
        end
        await_event();
    end
    warn(('%s did not get your tell (offline or zoning).%s'):format(t.name,
        m and ' They show "Not received" on the Raid Board.' or ''));
end

--- The game said our last line was refused: send it again (up to 3 times), after a pause.
local function resend_refused()
    local now = os.clock();
    if last_line == nil or now - last_at > 3 then return; end
    retries = retries + 1;
    if retries > 3 then warn('A line was refused 3 times and dropped: ' .. last_line:sub(1, 60)); retries = 0; last_line = nil; return; end
    table.insert(queue, 1, last_line);
    last_line = nil;
    next_send = now + 3;
end

--------------------------------------------------------------------------------
-- Leader: the session
--------------------------------------------------------------------------------
local SB = data.SB;   -- the standby "party": always the one after the last real party
local OH = data.OH;   -- the outside heal "party": after standby
local OA = data.OA;   -- the outside add "party": after outside heal

local function blank_party(label) return { label = label, slots = { '', '', '', '', '', '' } }; end
local function standby_party()
    local slots = {};
    for s = 1, data.SB_SLOTS do slots[s] = 'ANY'; end
    return { label = 'Standby', standby = true, slots = slots };
end
local function outside_party()
    return { label = 'Outside Heal', outside = true, slots = { 'HEALER', 'HEALER', '', '', '', '' } };
end
--- Outside Add: a group outside the alliance. Its slots start unused (pick jobs to use it).
local function outside_add_party()
    return { label = 'Outside Add', outside_add = true, slots = { '', '', '', '', '', '' } };
end
--- The default standby / outside heal / outside add slots (a fight without its own uses these).
function raid.default_standby_slots() return standby_party().slots; end
function raid.default_outside_slots() return outside_party().slots; end
function raid.default_outside_add_slots() return outside_add_party().slots; end

--- A fight's own standby, outside heal and outside add (6 slots each), saved as fight.standby / .outside / .outside_add
--- = { slots = { ... } }. Fights saved before 1.4.0 have neither: nil.
local function fight_extra(f, key, make, n, blank)
    local src = f and f[key] and f[key].slots;
    if type(src) ~= 'table' then return nil; end
    local party = make();
    for s = 1, n do
        local v = src[s];
        party.slots[s] = (v == nil) and blank or data.norm_req(v);
    end
    return party;
end

--- The board's shape: always 3 parties (blank ones added) and the standby party after them.
local function comp_from_fight(f)
    local comp = {};
    for p = 1, data.MAX_PARTIES do
        local src = f.parties and f.parties[p];
        if src then
            local slots = {};
            for s = 1, data.SLOTS do slots[s] = data.norm_req(src.slots and src.slots[s]); end
            comp[p] = { label = src.label or ('Party ' .. p), slots = slots };
        else
            comp[p] = blank_party('Party ' .. p);
        end
    end
    comp[SB] = fight_extra(f, 'standby', standby_party, data.SB_SLOTS, 'ANY') or standby_party();
    comp[OH] = fight_extra(f, 'outside', outside_party, data.SLOTS, '') or outside_party();
    comp[OA] = fight_extra(f, 'outside_add', outside_add_party, data.SLOTS, '') or outside_add_party();
    return comp;
end
raid.comp_from_fight = comp_from_fight;

local function blank_cell() return { name = '', job = '', sub = '', lock = false }; end

--- Brings a raid (also one saved by an older version) to the current shape.
local function shape(r)
    local parties, cells = {}, {};
    for p, party in ipairs(r.comp or {}) do
        if party.standby then
            cells[SB] = r.assign and r.assign[p] or nil;
            parties.sb = party;
        elseif party.outside_add then
            cells[OA] = r.assign and r.assign[p] or nil;
            parties.oa = party;
        elseif party.outside then
            cells[OH] = r.assign and r.assign[p] or nil;
            parties.oh = party;
        elseif #parties < data.MAX_PARTIES then
            parties[#parties + 1] = party;
            cells[#parties] = r.assign and r.assign[p] or nil;
        end
    end
    local comp, assign = {}, {};
    for p = 1, data.MAX_PARTIES do
        comp[p] = parties[p] or blank_party('Party ' .. p);
        assign[p] = cells[p] or {};
    end
    comp[SB] = parties.sb or standby_party();
    assign[SB] = cells[SB] or {};
    comp[OH] = parties.oh or outside_party();
    assign[OH] = cells[OH] or {};
    comp[OA] = parties.oa or outside_add_party();
    assign[OA] = cells[OA] or {};
    for s = #comp[SB].slots + 1, data.SB_SLOTS do comp[SB].slots[s] = 'ANY'; end   -- older standby: fewer slots
    for s = #comp[SB].slots, data.SB_SLOTS + 1, -1 do comp[SB].slots[s] = nil; end  -- older standby: 12 slots
    for s = #assign[SB], data.SB_SLOTS + 1, -1 do assign[SB][s] = nil; end          -- (7-12 become unassigned)
    for p = 1, data.LAST do
        for s = 1, data.nslots(p) do assign[p][s] = assign[p][s] or blank_cell(); end
    end
    r.comp, r.assign, r.standby, r.v = comp, assign, nil, 5;
end

local function empty_grid()
    local g = {};
    for p = 1, data.LAST do
        g[p] = {};
        for s = 1, data.nslots(p) do g[p][s] = blank_cell(); end
    end
    return g;
end

function raid.get()
    local r = store.me and store.me.raid or nil;
    if r and r.v ~= 5 then shape(r); end
    return r;
end

--- Starts (or restarts) a leader session for a fight. Keeps registrations when keep_roster.
function raid.start(fight, keep_roster)
    local old = raid.get();
    local r = {
        id      = new_id(),
        fight   = fight.name or 'Raid',
        comp    = comp_from_fight(fight),
        notes   = fight.notes or '',
        roster  = (keep_roster and old and old.roster) or {},
        mode    = (old and old.mode) or 'auto',
        posted  = false,
        v       = 5,
    };
    r.assign = empty_grid();
    store.me.raid = r;
    store.save();
    return r;
end

--- Puts another fight's composition on the board, keeping the session and its registrations.
function raid.use_fight(fight)
    local r = raid.get();
    if r == nil then return raid.start(fight, false); end
    local sb, oh, oa = r.comp[SB], r.comp[OH], r.comp[OA];
    r.fight  = fight.name or r.fight;
    r.comp   = comp_from_fight(fight);
    -- a fight with its own standby / outside heal uses them; else they stay as the leader set them
    if not (fight.standby and fight.standby.slots) then r.comp[SB] = sb or r.comp[SB]; end
    if not (fight.outside and fight.outside.slots) then r.comp[OH] = oh or r.comp[OH]; end
    if not (fight.outside_add and fight.outside_add.slots) then r.comp[OA] = oa or r.comp[OA]; end
    r.notes  = fight.notes or '';
    r.assign = empty_grid();
    r.posted = false;
    if r.mode == 'auto' then raid.auto(); end
    store.save();
    return r;
end

--- Ends the raid: your own assignment of it goes too, and with notify every signed-up member gets an
--- [RR:END] tell that clears theirs (their assignment, waiting box and raid check).
function raid.end_session(notify)
    local r, me = raid.get(), raid.my_name();
    if r then
        if notify then
            local n = 0;
            for name in pairs(r.roster or {}) do
                if name ~= me then
                    tell(name, ('[RR:END:%s] %s is over: your assignment is cleared.'):format(r.id, clean(r.fight or 'The raid', 30)));
                    n = n + 1;
                end
            end
            if n > 0 then say(('Raid ended: telling %d member%s.'):format(n, n == 1 and '' or 's')); end
        end
        if raid.pending and raid.pending.id == r.id then raid.pending = nil; end
    end
    -- your own assignment from a raid you led goes, this one or an older one left over
    local m = raid.mine();
    if m and ((r and m.id == r.id) or cap(m.leader or '') == me) then store.me.mine = nil; end
    local w = raid.waiting();
    if w and cap(w.leader or '') == me then store.me.waiting = nil; end
    store.me.raid = nil;
    store.save();
    if raid.events.on_ended then raid.events.on_ended(); end
end

--- Forgets your saved assignment (and the waiting box): My Assignment's Clear button.
function raid.clear_mine()
    store.me.mine = nil;
    if store.me and rawget(store.me, 'waiting') ~= nil then store.me.waiting = nil; end
    store.save();
    if raid.events.on_ended then raid.events.on_ended(); end
end

--- The leader counts as a member too, with their own saved jobs.
--- Party leader: invites these players to your party (/pcmd add), through the send queue so the
--- game takes each one (one every couple of seconds).
function raid.invite(names)
    local n = 0;
    for _, name in ipairs(names) do
        name = cap(name);
        if name ~= '' and name ~= raid.my_name() then send('/pcmd add ' .. name); n = n + 1; end
    end
    if n > 0 then say(('Inviting %d: %s.'):format(n, table.concat(names, ', '))); end
    return n;
end

--- Party leader: players who are in another party of the alliance cannot be invited until they leave
--- it, so they get a plain tell (anyone can read it, addon or not) asking them to.
function raid.ask_leave(names, where)
    local n = 0;
    for _, name in ipairs(names) do
        name = cap(name);
        if name ~= '' and name ~= raid.my_name() then
            tell(name, ('Please leave your party: I am inviting you to %s.'):format(where or 'my party'));
            n = n + 1;
        end
    end
    if n > 0 then say(('Asked %d to leave their party: %s.'):format(n, table.concat(names, ', '))); end
    return n;
end

--- What the search server says about a player, in words, and a colour key for the UI.
function raid.sea_words(r)
    if r == nil then return 'not checked', 'dim'; end
    if r.state == 'online' then
        if r.leader and r.party then return 'leads a party', 'gold'; end
        if r.party then return 'in a party', 'acc'; end
        return 'online, no party', 'text';
    end
    if r.state == 'offline' then return 'offline', 'mute'; end
    return 'not found (' .. tostring(r.why or '?') .. ')', 'dim';
end

--- Party leader: looks each player up on the search server first (quietly, no /sea). Anyone in a
--- party gets the leave-party tell; the rest are invited; offline players are skipped.
function raid.invite_checked(names, where)
    local me, list = raid.my_name(), {};
    for _, n in ipairs(names) do
        n = cap(n);
        if n ~= '' and n ~= me then list[#list + 1] = n; end
    end
    if #list == 0 then return; end
    search.check(list, function (res)
        local inv, busy, off = {}, {}, {};
        for _, n in ipairs(list) do
            local r = res[n];
            if r and r.state == 'online' and r.party then busy[#busy + 1] = n;
            elseif r and r.state == 'offline' then off[#off + 1] = n;
            else inv[#inv + 1] = n; end   -- online, or the look-up failed: invite anyway
        end
        if #busy > 0 then raid.ask_leave(busy, where); end
        if #inv > 0 then raid.invite(inv); end
        if #off > 0 then say(('Offline, not invited: %s.'):format(table.concat(off, ', '))); end
    end, 15);
end

--- /roles sea <name>: the quiet look-up, printed (to check it works on this server).
function raid.sea(name)
    name = cap(name or '');
    if name == '' then warn('/roles sea <name>'); return; end
    if not search.available then warn('No socket library: the search look-up cannot run.'); return; end
    say(('Looking up %s on the search server...'):format(name));
    search.check({ name }, function (res)
        local r = res[name];
        local words = raid.sea_words(r);
        say(('%s: %s%s'):format(name, words, (r and r.flags) and ('  (flags 0x%04X)'):format(r.flags) or ''));
    end, 0);
end

--- Every frame: the search look-ups move along (never waits).
function raid.sea_poll() search.poll(); end

--- For the UI: queue a look-up when the last one is over a minute old; and the last result.
function raid.sea_check(names) search.check(names); end
function raid.sea_result(name) return search.result(name); end

--- Your edited jobs reach your own board, if you are already signed up there.
function raid.refresh_self()
    local r, me = raid.get(), raid.my_name();
    if r and me and r.roster[me] then raid.add_self(); end
end

function raid.add_self()
    local r, me = raid.get(), raid.my_name();
    if r == nil or me == nil or #store.me.jobs == 0 then return; end
    local cur = r.roster[me];
    local pair = cap(rawget(store.me, 'pair') or '');
    r.roster[me] = { jobs = store.copy(store.me.jobs), subs = store.copy(store.me.subs or {}), gear = store.copy(store.me.gear or {}), src = 'self', addon = true, t = os.time(), ack = cur and cur.ack or false, out = cur and cur.out,
                     pair = pair ~= '' and pair or nil };
end

--------------------------------------------------------------------------------
-- Saved sign-ups: every sign-up the leader gets (or types) is kept here, across raids, so
-- people can be brought into a later raid without signing up again.
--------------------------------------------------------------------------------
function raid.saved()
    store.me.repo = store.me.repo or {};
    return store.me.repo;
end

--- Saves (or refreshes) someone's sign-up. A newer sign-up replaces the old one and moves it to the top.
local function remember(name, e)
    if name == '' or name == raid.my_name() then return; end
    local old = raid.saved()[name];
    if e.src == 'saved' and old then return; end   -- brought in from Saved: nothing new to keep
    -- rawget: saved tables are read back with table methods (count, first, ...), so a key a
    -- pre-1.4.0 sign-up lacks would read as that method, not nil
    local o_t     = old and tonumber(rawget(old, 't')) or 0;
    local o_first = old and tonumber(rawget(old, 'first')) or o_t;
    local o_count = old and tonumber(rawget(old, 'count')) or 1;
    raid.saved()[name] = { jobs = store.copy(e.jobs or {}), subs = store.copy(e.subs or {}), gear = store.copy(e.gear or {}),
                           src = e.src, addon = e.addon, ver = e.ver, pair = rawget(e, 'pair'), t = os.time(), first = old and o_first > 0 and o_first or os.time(),
                           -- one sign-up arrives in several tells: those within a minute count once
                           count = old and ((os.time() - o_t < 60) and o_count or o_count + 1) or 1 };
end
raid.remember = remember;

--- Sign-ups made before saving existed (or by an older version) get saved too.
function raid.save_roster()
    local r = raid.get();
    if r == nil then return; end
    local saved = raid.saved();
    for name, m in pairs(r.roster) do
        if saved[name] == nil and m.src ~= 'self' then remember(name, m); end
    end
end

--- Brings a saved sign-up into the running raid.
function raid.move_up(name)
    local e = raid.saved()[name];
    if e == nil or raid.get() == nil then return false; end
    return raid.register(name, store.copy(e.jobs), 'saved', e.addon, store.copy(e.subs), store.copy(e.gear), rawget(e, 'pair') or '');
end

--- Takes a member out of the running raid (and its slots); their sign-up stays saved.
function raid.move_down(name)
    local r = raid.get();
    if r == nil or r.roster[name] == nil then return; end
    if raid.saved()[name] == nil then remember(name, r.roster[name]); end   -- not a new sign-up: keep the saved one
    raid.remove(name);
end

function raid.forget(name)
    raid.saved()[name] = nil;
    store.save();
end

--- pair: their main / alt to keep in the same party (nil = keep what is known, '' = none).
function raid.register(name, jobs, src, addon, subs, gear, pair)
    local r = raid.get();
    name = cap(name);
    if r == nil or name == '' then return false; end
    local cur = r.roster[name] or {};
    if pair == nil then pair = rawget(cur, 'pair'); else pair = cap(pair); end
    if pair == '' or pair == name then pair = nil; end
    r.roster[name] = { jobs = jobs, subs = subs or cur.subs or {}, gear = gear or cur.gear or {}, src = src,
                       addon = addon or cur.addon or false, t = os.time(), ack = false, out = cur.out, ver = cur.ver, pair = pair };
    if src ~= 'self' then remember(name, r.roster[name]); end
    if r.mode == 'auto' and r.posted == false then raid.auto(); end
    store.save();
    return true;
end

--- Takes a member out of every slot.
local function unplace(r, name)
    for _, party in ipairs(r.assign) do
        for _, c in ipairs(party) do
            if c.name == name and name ~= '' then c.name, c.job, c.sub, c.lock = '', '', '', false; end
        end
    end
end

function raid.remove(name)
    local r = raid.get();
    if r == nil then return; end
    r.roster[name] = nil;
    unplace(r, name);
    store.save();
end

--- Main / alt links --------------------------------------------------------------------------
--- Your own other character (main or alt): sent with your jobs, so the leader keeps you together.
function raid.my_pair() return cap(rawget(store.me, 'pair') or ''); end
function raid.set_my_pair(name)
    name = cap(name or '');
    if name == raid.my_name() then name = ''; end
    store.me.pair = name;
    raid.refresh_self();
    store.save();
end

--- Leader: links a member with their main / alt (other = '' unlinks them, both ways).
function raid.set_pair(name, other)
    local r = raid.get();
    name, other = cap(name or ''), cap(other or '');
    if r == nil or r.roster[name] == nil or other == name then return; end
    local m = r.roster[name];
    if other == '' then
        local was = rawget(m, 'pair');
        m.pair = nil;
        for n, x in pairs(r.roster) do if rawget(x, 'pair') == name then x.pair = nil; end end
        if was and r.roster[was] and rawget(r.roster[was], 'pair') == name then r.roster[was].pair = nil; end
    else
        m.pair = other;
    end
    local sv = raid.saved()[name];
    if sv then sv.pair = m.pair; end
    if r.mode == 'auto' and r.posted == false then raid.auto(); end
    store.save();
end

--- The linked groups in this raid (each a sorted list of names; only members signed up count).
function raid.pair_groups()
    local r = raid.get();
    if r == nil then return {}; end
    return solver.groups(r.roster);
end

--- Who a member is linked with in this raid (a list of the others), or nil.
function raid.linked_with(name)
    for _, g in ipairs(raid.pair_groups()) do
        for _, n in ipairs(g) do
            if n == name then
                local others = {};
                for _, o in ipairs(g) do if o ~= name then others[#others + 1] = o; end end
                return others;
            end
        end
    end
    return nil;
end

--- Linked groups the board has in different parties: { { names = {...}, where = 'A P1, B P2' } }.
function raid.split_groups()
    local out = {};
    for _, g in ipairs(raid.pair_groups()) do
        local seen, parts, first, split = {}, {}, nil, false;
        for _, n in ipairs(g) do
            local p = raid.slot_of(n);
            if p then
                parts[#parts + 1] = ('%s in %s'):format(n, (p == SB and 'Standby') or (p == OH and 'Outside Heal') or (p == OA and 'Outside Add') or ('Party ' .. p));
                if first == nil then first = p; elseif p ~= first then split = true; end
            end
        end
        if split then out[#out + 1] = { names = g, where = table.concat(parts, ', ') }; end
    end
    return out;
end

--- Sits a member out (or brings them back): out of every slot, but still registered.
function raid.set_out(name, out)
    local r = raid.get();
    if r == nil or r.roster[name] == nil then return; end
    r.roster[name].out = out;
    if out then unplace(r, name); end
    if r.mode == 'auto' then raid.auto(); end
    store.save();
end

function raid.fit_grid()
    local r = raid.get();
    if r then shape(r); end
end

--- Auto-fill, in turn: the 3 parties, then outside heal, then outside add, then standby, each from whoever is left.
function raid.auto()
    local r = raid.get();
    if r == nil then return; end
    shape(r);
    local locked = {};      -- names locked in a later stage stay out of the earlier ones
    for _, p in ipairs({ SB, OH, OA }) do
        for _, c in ipairs(r.assign[p]) do if c.lock and c.name ~= '' then locked[c.name] = p; end end
    end
    local taken, out = {}, {};
    local function stage(ps, own)
        local comp, cells, roster = {}, {}, {};
        for i, p in ipairs(ps) do comp[i], cells[i] = r.comp[p], r.assign[p]; end
        for n, m in pairs(r.roster) do
            if not taken[n] and (locked[n] == nil or locked[n] == own) then roster[n] = m; end
        end
        local res = solver.solve(comp, cells, roster);
        for i, p in ipairs(ps) do
            out[p] = res[i];
            for _, c in ipairs(res[i]) do if c.name ~= '' then taken[c.name] = true; end end
        end
    end
    stage({ 1, 2, 3 }, nil);
    stage({ OH }, OH);
    stage({ OA }, OA);
    stage({ SB }, SB);
    r.assign = out;
    store.save();
end

function raid.clear_assign(keep_locks)
    local r = raid.get();
    if r == nil then return; end
    for _, party in ipairs(r.assign) do
        for _, c in ipairs(party) do
            if not (keep_locks and c.lock) then c.name, c.job, c.sub, c.lock = '', '', '', false; end
        end
    end
    store.save();
end

--- Puts a member in a slot (manual). Moves them out of any other slot. Locks it.
function raid.set_slot(p, s, name)
    local r = raid.get();
    if r == nil then return; end
    unplace(r, name);
    local cell = r.assign[p][s];
    if name == '' then
        cell.name, cell.job, cell.sub, cell.lock = '', '', '', false;
    else
        local m = r.roster[name];
        if m then m.out = nil; end
        local req = r.comp[p].slots[s];
        local _, job = solver.cost(req ~= '' and req or 'ANY', m or {});
        local _, want = data.split_req(req);
        cell.name, cell.job, cell.lock = name, job or (m and m.jobs[1]) or '', true;
        cell.sub = data.pick_sub(m, cell.job, want);
    end
    store.save();
end

--------------------------------------------------------------------------------
-- Lineups: a finished board saved with its fight (in fights.json), to put back another night.
-- { name, t, comp = the board's parties and slot jobs, cells = { { p, s, name, job, sub } },
--   people = { [name] = their sign-up: jobs, subs, gear, pair } }
--------------------------------------------------------------------------------

--- The saved fight this raid was started from (by name), or nil.
function raid.fight_entry()
    local r = raid.get();
    if r == nil then return nil; end
    for _, f in ipairs(store.fights or {}) do
        if f.name == r.fight then return f; end
    end
    return nil;
end

--- The lineups saved for this raid's fight (a list; empty when none, or no saved fight).
function raid.lineups()
    local f = raid.fight_entry();
    if f == nil then return {}; end
    if type(rawget(f, 'lineups')) ~= 'table' then f.lineups = {}; end
    return f.lineups;
end

--- How many people a lineup places.
function raid.lineup_size(l)
    return type(l.cells) == 'table' and #l.cells or 0;
end

--- Saves the board as a lineup of this fight (the same name replaces that lineup). Returns ok, message.
function raid.save_lineup(name)
    local r, f = raid.get(), raid.fight_entry();
    if r == nil then return false, 'Start a raid first.'; end
    if f == nil then return false, ('"%s" is not a saved fight: save it on Fights first.'):format(r.fight or '?'); end
    name = clean(name or '', 30);
    if name == '' then name = os.date('%b %d %H:%M'); end
    local l = { name = name, t = os.time(), comp = store.copy(r.comp), cells = {}, people = {} };
    for p, party in ipairs(r.assign) do
        for s, c in ipairs(party) do
            if c.name ~= '' then
                l.cells[#l.cells + 1] = { p = p, s = s, name = c.name, job = c.job or '', sub = c.sub or '' };
                local m = r.roster[c.name];
                if m then
                    l.people[c.name] = { jobs = store.copy(m.jobs or {}), subs = store.copy(m.subs or {}),
                                         gear = store.copy(m.gear or {}), addon = m.addon, pair = rawget(m, 'pair') };
                end
            end
        end
    end
    if #l.cells == 0 then return false, 'The board is empty: place people first.'; end
    local list = raid.lineups();
    local at = #list + 1;
    for i, x in ipairs(list) do if x.name == name then at = i; end end
    list[at] = l;
    store.save_fights();
    return true, ('Saved lineup "%s" for %s: %d people.'):format(name, f.name, #l.cells);
end

--- Puts a lineup on the board: its parties and slot jobs, and everyone in their slot and job, locked.
--- all = also sign up the ones not in this raid yet (from the lineup's copy of their jobs); otherwise
--- only people already signed up are placed. Returns ok, message.
function raid.load_lineup(i, all)
    local r = raid.get();
    local l = raid.lineups()[i];
    if r == nil or l == nil then return false, 'No such lineup.'; end
    if type(l.comp) == 'table' then
        for p = 1, data.LAST do
            if type(l.comp[p]) == 'table' then r.comp[p] = store.copy(l.comp[p]); end
        end
    end
    r.assign = empty_grid();
    local placed, brought, missing = 0, {}, {};
    for _, c in ipairs(l.cells or {}) do
        local p, s, name = tonumber(c.p), tonumber(c.s), cap(c.name or '');
        local cell = p and s and r.assign[p] and r.assign[p][s];
        if cell and name ~= '' then
            if r.roster[name] == nil and all then
                local e = (type(l.people) == 'table' and l.people[name]) or raid.saved()[name];
                if e and e.jobs and #e.jobs > 0 then
                    r.roster[name] = { jobs = store.copy(e.jobs), subs = store.copy(e.subs or {}), gear = store.copy(e.gear or {}),
                                       src = 'saved', addon = e.addon or false, t = os.time(), ack = false, pair = rawget(e, 'pair') };
                    brought[#brought + 1] = name;
                end
            end
            if r.roster[name] then
                r.roster[name].out = nil;
                cell.name, cell.job, cell.sub, cell.lock = name, c.job or '', c.sub or '', true;
                placed = placed + 1;
            else
                missing[#missing + 1] = name;
            end
        end
    end
    store.save();
    local msg = ('Lineup "%s": %d placed (locked)'):format(l.name or '?', placed);
    if #brought > 0 then msg = msg .. ('; signed up from the lineup: %s'):format(table.concat(brought, ', ')); end
    if #missing > 0 then msg = msg .. ('; not signed up, left open: %s'):format(table.concat(missing, ', ')); end
    return true, msg .. '.';
end

function raid.delete_lineup(i)
    local list = raid.lineups();
    if list[i] == nil then return; end
    table.remove(list, i);
    store.save_fights();
end

--- Changes a slot's job (the yellow requirement). Whoever is in it takes the new job: their best fit
--- for it (gear, then their order), or, for a locked member who did not list it, that job as it is.
--- Someone free who cannot play it leaves the slot (auto-assign then fills it).
--- Returns 'refit' | 'forced' | 'cleared' | nil (empty slot).
function raid.set_req(p, s, req)
    local r = raid.get();
    if r == nil then return nil; end
    r.comp[p].slots[s] = req;
    local cell = r.assign[p][s];
    local result = nil;
    if cell.name ~= '' then
        local m = r.roster[cell.name] or {};
        local main, want = data.split_req(req);
        local _, job = solver.cost(req ~= '' and req or 'ANY', m);
        if job then
            cell.job = job;
            cell.sub = data.pick_sub(m, job, want);
            result = 'refit';
        elseif cell.lock and data.JOB_ID[main] then
            cell.job = main;
            cell.sub = (want ~= '' and want) or data.pick_sub(m, main, '');
            result = 'forced';
        elseif not cell.lock then
            cell.name, cell.job, cell.sub = '', '', '';
            result = 'cleared';
        end
    end
    if r.mode == 'auto' then raid.auto(); end
    store.save();
    return result;
end

--- Puts a member in the first open standby slot. Returns false when standby is full.
function raid.to_standby(name)
    local r = raid.get();
    if r == nil then return false; end
    for s, c in ipairs(r.assign[SB]) do
        if c.name == '' then raid.set_slot(SB, s, name); return true; end
    end
    return false;
end

--------------------------------------------------------------------------------
-- Party leaders: one per party (parties, outside heal, outside add; not standby), kept by name in
-- r.leads[p]. Only counts while that person is still in that party.
--------------------------------------------------------------------------------
function raid.can_lead(p) return p ~= SB and p >= 1 and p <= data.LAST; end

function raid.party_leader(p)
    local r = raid.get();
    local name = r and r.leads and r.leads[tostring(p)];
    if name == nil or name == '' then return nil; end
    for _, c in ipairs(r.assign[p] or {}) do if c.name == name then return name; end end
    return nil;
end

--- Makes `name` party p's leader; the same name again (or nil) clears it.
function raid.set_party_leader(p, name)
    local r = raid.get();
    if r == nil or not raid.can_lead(p) then return; end
    r.leads = r.leads or {};
    local key = tostring(p);
    if name == nil or r.leads[key] == name then r.leads[key] = nil; else r.leads[key] = name; end
    store.save();
end

--- Swaps two sections of the board (the parties, Standby, Outside Heal, Outside Add): their slot jobs, label,
--- the members in them, locks and party leader all move together, so "Party 1" can be the BLM party instead of
--- the tank party, or the outside heal group can trade places with a party. Each place keeps what it is
--- (Standby stays standby, and so on). A party that ends up with a plain 'Party N' or a section's own name is
--- renamed to its number. Standby has no party leader, so one moved there is dropped.
local SECTION_NAMES = { Standby = true, ['Outside Heal'] = true, ['Outside Add'] = true };
function raid.swap_parties(a, b)
    local r = raid.get();
    if r == nil or a == b then return; end
    if a < 1 or b < 1 or a > data.LAST or b > data.LAST then return; end
    local function kind(c) return { c.standby, c.outside, c.outside_add }; end
    local ka, kb = kind(r.comp[a]), kind(r.comp[b]);
    r.comp[a], r.comp[b] = r.comp[b], r.comp[a];
    r.assign[a], r.assign[b] = r.assign[b], r.assign[a];
    for _, x in ipairs({ { a, ka }, { b, kb } }) do
        local p, k = x[1], x[2];
        local c = r.comp[p];
        c.standby, c.outside, c.outside_add = k[1], k[2], k[3];
        if p <= data.MAX_PARTIES then
            local l = c.label or '';
            if l == '' or SECTION_NAMES[l] or l:match('^Party %d+$') then c.label = 'Party ' .. p; end
        end
        for s = 1, data.nslots(p) do r.assign[p][s] = r.assign[p][s] or blank_cell(); end
    end
    r.leads = r.leads or {};
    local la, lb = tostring(a), tostring(b);
    r.leads[la], r.leads[lb] = r.leads[lb], r.leads[la];
    r.leads[tostring(SB)] = nil;
    store.save();
end

--- What a party is called in the leader tells: 'Party 1 (Tank Party)', 'Outside Heal', 'Outside Add'.
local function party_title(r, p)
    if p == OH then return 'Outside Heal'; end
    if p == OA then return 'Outside Add'; end
    local label = clean(r.comp[p] and r.comp[p].label or '', 20);
    return label ~= '' and ('Party %d (%s)'):format(p, label) or ('Party %d'):format(p);
end

--- After a post: each party leader is told who to invite, and everyone else who will invite them.
function raid.tell_leaders(only)
    local r = raid.get();
    if r == nil then return 0; end
    local me = raid.my_name();
    local n = 0;
    for p = 1, data.LAST do
        local lead = raid.can_lead(p) and raid.party_leader(p) or nil;
        if only and not only[p] then
            lead = nil;
        elseif lead == nil and only and raid.can_lead(p) then
            -- after a change: this party's leader was cleared, so its members hear that
            local tag = ('[RR:LDR:%s:%d:]'):format(r.id, p);
            for _, o in ipairs(raid.members_of(p)) do
                if o ~= me then tell(o, ('%s %s has no party leader now.'):format(tag, party_title(r, p))); end
            end
        end
        if lead then
            local others = {};
            for _, name in ipairs(raid.members_of(p)) do if name ~= lead then others[#others + 1] = name; end end
            if #others > 0 then
                local title = party_title(r, p);
                local tag = ('[RR:LDR:%s:%d:%s]'):format(r.id, p, lead);
                if lead == me then
                    say(('You lead %s: invite %s.'):format(title, table.concat(others, ', ')));
                else
                    tell(lead, ('%s You are the party leader of %s: invite %s.'):format(tag, title, table.concat(others, ', ')));
                end
                for _, o in ipairs(others) do
                    if o ~= me then
                        tell(o, ('%s %s is the party leader of %s and will invite you.'):format(tag, lead, title));
                    else
                        say(('%s leads %s and will invite you.'):format(lead, title));
                    end
                end
                n = n + 1;
            end
        end
    end
    return n;
end

--- Where a member is assigned: p, s, cell (or nil). p == data.SB is the standby party.
function raid.slot_of(name)
    local r = raid.get();
    if r == nil then return nil; end
    for p, party in ipairs(r.assign) do
        for s, c in ipairs(party) do
            if c.name == name then return p, s, c; end
        end
    end
    return nil;
end

--- Registered, not sitting out, and in no slot (not even standby): the Unassigned Role list.
function raid.unassigned()
    local r = raid.get();
    local out = {};
    if r == nil then return out; end
    for name, m in pairs(r.roster) do
        if not raid.slot_of(name) and not m.out then out[#out + 1] = name; end
    end
    table.sort(out);
    return out;
end

--- A party's members in slot order (SB = standby, OH = outside heal).
function raid.members_of(p)
    local r = raid.get();
    local out = {};
    if r == nil then return out; end
    for _, c in ipairs(r.assign[p]) do if c.name ~= '' then out[#out + 1] = c.name; end end
    return out;
end

function raid.standby() return raid.members_of(SB); end

--- Everyone the leader knows of: registered or in the alliance. { name, reg, ally }
function raid.roll()
    local r = raid.get();
    local ally = raid.alliance();
    local names, seen = {}, {};
    for name in pairs(r and r.roster or {}) do names[#names + 1] = name; seen[name] = true; end
    for name in pairs(ally) do if not seen[name] then names[#names + 1] = name; end end
    table.sort(names);
    local out = {};
    for _, name in ipairs(names) do
        out[#out + 1] = { name = name, reg = r and r.roster[name] or nil, ally = ally[name] };
    end
    return out;
end

--------------------------------------------------------------------------------
-- Leader: talking to the raid
--------------------------------------------------------------------------------
local function poll_tag(r)
    return ('[RR:POLL:%s:%s]'):format(r.id, raid.my_name() or '?');
end

--- Before sending to party chat: warns when it would reach nobody, or only your own party.
local function check_reach(ch)
    if (ch or store.me.cfg.channel or 'p') ~= 'p' then return; end
    local ally, n = raid.alliance();
    if n <= 1 then
        warn('You are not in a party: party chat reaches nobody. Form the party/alliance first, or turn on a linkshell (Raid Board: Post ... to, Roll Call: Send to).');
    elseif not raid.in_alliance() then
        warn(('Not in an alliance yet: party chat only reaches your own party (%d). Form the alliance first, or use a linkshell (Raid Board: Post ... to, Roll Call: Send to).'):format(n));
    end
end
raid.check_reach = check_reach;

--------------------------------------------------------------------------------
-- Tell lists: saved lists of names the raid check can go to by tell (Roll Call: Send to > Tell list;
-- managed on the Tell Lists page). Each name has a check box: only checked names are told.
--   store.me.tell_lists = { { title = 'My list', people = { { who = 'Name', on = true }, ... } }, ... }
--   store.me.tell_pick  = the title of the list in use
-- The single list from before (store.me.tell_list, names only) becomes 'My list', everyone checked; it
-- is left as it was for older copies. (rawget: a missing key must not read as a table method.)
--------------------------------------------------------------------------------
local function tl_all()
    local me = store.me;
    local lists = rawget(me, 'tell_lists');
    if type(lists) ~= 'table' then
        local people, old = {}, rawget(me, 'tell_list');
        for _, n in ipairs(type(old) == 'table' and old or {}) do
            if type(n) == 'string' and n ~= '' then people[#people + 1] = { who = n, on = true }; end
        end
        lists = { { title = 'My list', people = people } };
        me.tell_lists = lists;
    end
    if #lists == 0 then lists[1] = { title = 'My list', people = {} }; end
    for _, l in ipairs(lists) do
        if type(rawget(l, 'people')) ~= 'table' then l.people = {}; end
        if type(rawget(l, 'title')) ~= 'string' or l.title == '' then l.title = 'List'; end
    end
    return lists;
end

function raid.tell_lists() return tl_all(); end

--- The list in use: list, index.
function raid.tell_cur()
    local lists = tl_all();
    local pick = rawget(store.me, 'tell_pick');
    for i, l in ipairs(lists) do if l.title == pick then return l, i; end end
    store.me.tell_pick = lists[1].title;
    return lists[1], 1;
end

function raid.tell_use(i)
    local l = tl_all()[i];
    if l then store.me.tell_pick = l.title; store.save(); end
end

--- The checked names of the list in use: who the raid check is told to.
function raid.tell_list()
    local out = {};
    for _, p in ipairs(raid.tell_cur().people) do
        if p.on == true and type(p.who) == 'string' and p.who ~= '' then out[#out + 1] = p.who; end
    end
    return out;
end

--- How many names the list in use has: checked, all.
function raid.tell_counts()
    local people = raid.tell_cur().people;
    return #raid.tell_list(), #people;
end

local function tl_title_free(title)
    for _, l in ipairs(tl_all()) do if l.title:lower() == title:lower() then return false; end end
    return true;
end

--- A new list (empty, or a copy of the list in use), which becomes the list in use. Returns an error or nil.
function raid.tell_new(title, copy)
    title = tostring(title or ''):gsub('^%s+', ''):gsub('%s+$', ''):sub(1, 24);
    if title == '' then return 'Type a name for the list first.'; end
    if not tl_title_free(title) then return 'There is already a list called ' .. title .. '.'; end
    local people = {};
    if copy then for _, p in ipairs(raid.tell_cur().people) do people[#people + 1] = { who = p.who, on = p.on == true }; end end
    local lists = tl_all();
    lists[#lists + 1] = { title = title, people = people };
    store.me.tell_pick = title;
    store.save();
    return nil;
end

function raid.tell_rename(title)
    title = tostring(title or ''):gsub('^%s+', ''):gsub('%s+$', ''):sub(1, 24);
    if title == '' then return 'Type the new name first.'; end
    local l = raid.tell_cur();
    if l.title == title then return nil; end
    if not tl_title_free(title) then return 'There is already a list called ' .. title .. '.'; end
    l.title = title;
    store.me.tell_pick = title;
    store.save();
    return nil;
end

--- Deletes the list in use (the last list is emptied instead).
function raid.tell_delete()
    local lists = tl_all();
    local _, i = raid.tell_cur();
    if #lists <= 1 then lists[1].people = {}; else table.remove(lists, i); end
    store.me.tell_pick = lists[math.max(1, math.min(i, #lists))].title;
    store.save();
end

--- Adds names to the list in use, checked (not yourself, no repeats). Returns how many were new.
function raid.tell_list_add(names)
    local people, have, me, added = raid.tell_cur().people, {}, raid.my_name(), 0;
    for _, p in ipairs(people) do have[p.who] = true; end
    for _, n in ipairs(names) do
        n = cap(n);
        if n ~= '' and n ~= me and not have[n] then
            people[#people + 1] = { who = n, on = true };
            have[n] = true;
            added = added + 1;
        end
    end
    if added > 0 then
        table.sort(people, function (a, b) return a.who < b.who; end);
        store.save();
    end
    return added;
end

function raid.tell_list_remove(name)
    local people = raid.tell_cur().people;
    for k = #people, 1, -1 do if people[k].who == name then table.remove(people, k); end end
    store.save();
end

--- Checks or unchecks one name.
function raid.tell_check(name, on)
    for _, p in ipairs(raid.tell_cur().people) do if p.who == name then p.on = on and true or false; end end
    store.save();
end

--- Checks or unchecks every name (or only those in `only`, a set of names).
function raid.tell_check_all(on, only)
    for _, p in ipairs(raid.tell_cur().people) do
        if only == nil or only[p.who] then p.on = on and true or false; end
    end
    store.save();
end

--- Takes every unchecked name off the list in use. Returns how many.
function raid.tell_drop_unchecked()
    local people, n = raid.tell_cur().people, 0;
    for k = #people, 1, -1 do if people[k].on ~= true then table.remove(people, k); n = n + 1; end end
    store.save();
    return n;
end

function raid.tell_list_clear()
    raid.tell_cur().people = {};
    store.save();
end

--- Where the raid check goes: one or more of party/alliance, linkshell, linkshell 2 and the tell list,
--- kept in cfg.call_to as 'p,l,tells'. Empty (saved before this): the tell list or the Settings channel.
local CALL_KEYS = { 'p', 'l', 'l2', 'tells' };
raid.CALL_KEYS = CALL_KEYS;
function raid.call_set()
    local cfg = store.me.cfg;
    local set, s = {}, rawget(cfg, 'call_to');
    if type(s) == 'string' and s ~= '' then
        for k in s:gmatch('[%w]+') do set[k] = true; end
    elseif cfg.call_tells then
        set.tells = true;
    else
        set[cfg.channel or 'p'] = true;
    end
    return set;
end

--- Turns one place on or off. At least one stays on: returns false when it would leave none.
function raid.toggle_call(key)
    local set = raid.call_set();
    set[key] = (not set[key]) or nil;
    local out = {};
    for _, k in ipairs(CALL_KEYS) do if set[k] then out[#out + 1] = k; end end
    if #out == 0 then return false; end
    store.me.cfg.call_to = table.concat(out, ',');
    store.me.cfg.call_tells = set.tells == true;   -- shows the tell list editor
    store.save();
    return true;
end

--- Where the assignments are posted: one or more of party/alliance, linkshell, linkshell 2 and tells,
--- kept in cfg.post_to as 'p,l,tells'. Empty (saved before this): the Settings channel (cfg.channel).
--- Tells on: everyone with a slot is told their assignment (Tells alone: no chat lines at all). Tells
--- off: the chat lines, and tells as Settings say (Also tell each member).
local POST_KEYS = { 'p', 'l', 'l2', 'tells' };
raid.POST_KEYS = POST_KEYS;
function raid.post_set()
    local cfg = store.me.cfg;
    local set, s = {}, rawget(cfg, 'post_to');
    if type(s) == 'string' and s ~= '' then
        for k in s:gmatch('[%w]+') do if CHANNEL_CMD[k] or k == 'tells' then set[k] = true; end end
    end
    if next(set) == nil then set[cfg.channel or 'p'] = true; end
    return set;
end

--- Turns one channel on or off for the post. At least one stays on: returns false when it would leave none.
function raid.toggle_post(key)
    local cfg = store.me.cfg;
    -- the raid check keeps going where it went (before 1.4.0 it followed cfg.channel)
    local c = rawget(cfg, 'call_to');
    if type(c) ~= 'string' or c == '' then cfg.call_to = cfg.call_tells and 'tells' or (cfg.channel or 'p'); end
    local set = raid.post_set();
    set[key] = (not set[key]) or nil;
    local out = {};
    for _, k in ipairs(POST_KEYS) do if set[k] then out[#out + 1] = k; end end
    if #out == 0 then return false; end
    cfg.post_to = table.concat(out, ',');
    for _, k in ipairs(out) do   -- the Zerg rotation and older copies use the first chat channel
        if CHANNEL_CMD[k] then cfg.channel = k; break; end
    end
    store.save();
    return true;
end

function raid.post_target()
    local set, out = raid.post_set(), {};
    for _, k in ipairs(POST_KEYS) do if set[k] then out[#out + 1] = CHANNEL_NAME[k] or 'tells'; end end
    return table.concat(out, ' + ');
end

--- Where the raid check goes, for the UI and chat: 'linkshell + tell list (5)', ...
function raid.call_target()
    local set, out = raid.call_set(), {};
    for _, k in ipairs(CALL_KEYS) do
        if set[k] then out[#out + 1] = (k == 'tells') and ('tell list %s (%d)'):format(raid.tell_cur().title, #raid.tell_list()) or CHANNEL_NAME[k]; end
    end
    return #out > 0 and table.concat(out, ' + ') or 'chat';
end

function raid.poll()
    local r = raid.get();
    if r == nil then warn('Start a raid first (pick a fight).'); return; end
    local me = raid.my_name() or '?';
    local text = ('%s Raid check! No addon? /tell %s !rr WHM/SCH BLM/WHM  (or !rr help)'):format(poll_tag(r), me);
    -- the leader answers their own raid check too: the prompt (or Settings: send automatically / ignore)
    do
        local cfg = store.me.cfg;
        local p = { id = r.id, leader = me, fight = r.fight };
        if cfg.poll_reply == 'auto' and #store.me.jobs > 0 then
            raid.add_self();
            store.save();
        elseif cfg.poll_reply ~= 'off' then
            raid.pending = p;
            if raid.events.on_poll then raid.events.on_poll(p); end
        end
    end
    local set, sent = raid.call_set(), {};
    -- the channels first (one line each), then the tells
    for _, k in ipairs(CALL_KEYS) do
        if set[k] and CHANNEL_CMD[k] then
            if k == 'p' then check_reach('p'); end
            send(CHANNEL_CMD[k] .. ' ' .. text);
            sent[#sent + 1] = CHANNEL_NAME[k];
        end
    end
    if set.tells then
        local names = {};
        for _, n in ipairs(raid.tell_list()) do if n ~= me then names[#names + 1] = n; end end
        if #names == 0 then
            warn(('Tell list %s has no one checked: check names on the Tell Lists page (Roll Call > Tell Lists).'):format(raid.tell_cur().title));
        else
            for _, n in ipairs(names) do tell(n, text); end
            start_batch('Raid check tells', { POLL = true });
            local gap = math.max(MIN_GAP, tonumber(store.me.cfg.delay) or 2.5);
            say(('Raid check tells sending (%d people, about %d s).'):format(#names, math.ceil(#names * gap)));
        end
    end
    if #sent > 0 then say(('Raid check sent to %s.'):format(table.concat(sent, ', '))); end
end

--- What Raid check would send: { chans = { names }, tell_on, tells = { names }, list = title }.
function raid.poll_plan()
    local set, me = raid.call_set(), raid.my_name();
    local chans, tells = {}, {};
    for _, k in ipairs(CALL_KEYS) do if set[k] and CHANNEL_CMD[k] then chans[#chans + 1] = CHANNEL_NAME[k]; end end
    if set.tells then for _, n in ipairs(raid.tell_list()) do if n ~= me then tells[#tells + 1] = n; end end end
    return { chans = chans, tell_on = set.tells == true, tells = tells, list = raid.tell_cur().title };
end

--- Alliance members who have not sent their jobs (not yourself).
function raid.unregistered()
    local r = raid.get();
    local out = {};
    if r == nil then return out; end
    local me = raid.my_name();
    for name in pairs(raid.alliance()) do
        if r.roster[name] == nil and name ~= me then out[#out + 1] = name; end
    end
    table.sort(out);
    return out;
end

--- The second raid check: only to who is missing. Before the post: alliance members who have not sent
--- their jobs. After it: whoever did not receive their assignment or has not confirmed it.
--- Returns the names and what it does ('jobs' or 'assignments').
function raid.missing()
    local r = raid.get();
    if r and r.posted then return raid.unconfirmed(), 'assignments'; end
    return raid.unregistered(), 'jobs';
end

function raid.check_missing()
    local names, what = raid.missing();
    if #names == 0 then say(what == 'jobs' and 'Everyone in the alliance has sent their jobs.' or 'Everyone has confirmed: nothing to send.'); return 0; end
    if what == 'jobs' then raid.nudge(names); return #names; end
    return raid.resend();
end

--- Tells everyone in the alliance who has not registered (or `names`, if given).
function raid.nudge(names)
    local r = raid.get();
    if r == nil then return; end
    local me = raid.my_name() or '?';
    if names == nil then
        names = {};
        for name in pairs(raid.alliance()) do
            if r.roster[name] == nil and name ~= me then names[#names + 1] = name; end
        end
    end
    for _, name in ipairs(names) do
        tell(name, ('%s Please send your jobs: /tell %s !rr WHM/SCH BLM/WHM ...'):format(poll_tag(r), me));
    end
    say(('Nudged %d member(s).'):format(#names));
end

local function party_lines(r, p)
    local party = r.comp[p];
    local items = {};
    for s = 1, data.nslots(p) do
        local req = party.slots[s];
        local c = r.assign[p][s];
        if (req ~= '' and p <= data.MAX_PARTIES) or c.name ~= '' then
            if c.name ~= '' then items[#items + 1] = ('%s %s'):format(c.name, c.job ~= '' and data.job_sub(c.job, c.sub) or '?');
            else items[#items + 1] = ('?%s'):format(data.req_label(req):upper()); end
        end
    end
    local lines, cur = {}, ('[RR:ASG:%s:%d] %s:'):format(r.id, p, clean(party.label, 20));
    local first = true;
    for _, it in ipairs(items) do
        local add = (first and ' ' or ', ') .. it;
        if #cur + #add > 100 then
            lines[#lines + 1] = cur;
            cur = ('[RR:ASG:%s:%d+]'):format(r.id, p);
            add = ' ' .. it;
        end
        cur = cur .. add;
        first = false;
    end
    lines[#lines + 1] = cur;
    return lines;
end

--- Does this member also need a tell? Settings 'all'; players without the addon; and, when the
--- assignments go to party chat, anyone not in the alliance (standby, outside heal, people who
--- signed up by tell): party chat never reaches them.
local function needs_tell(r, name, mode, ally)
    if mode == 'off' then return false; end
    if mode == 'all' then return true; end
    local m = r.roster[name];
    if not (m and m.addon) then return true; end
    local ps = raid.post_set();
    return ps.p == true and not ps.l and not ps.l2 and ally[name] == nil;
end

local snapshot;   -- (below, with the changes since the post; the post takes one)
local own_assignment;   -- (below: the leader's own assignment, straight from the board)
local assignment_came;  -- (below, with the member's side: an assignment arrived)

--- The Unassigned line(s) of a post: '[RR:UNA:<id>] Unassigned: A, B' (continued as :+). With nobody
--- unassigned, one empty line (members clear their list).
local function una_lines(r, un)
    local lines = {};
    local cur = ('[RR:UNA:%s] Unassigned:'):format(r.id);
    for i, name in ipairs(un) do
        local add = (i == 1 and ' ' or ', ') .. name;
        if #cur + #add > 100 then
            lines[#lines + 1] = cur;
            cur = ('[RR:UNA:%s:+]'):format(r.id);
            add = ' ' .. name;
        end
        cur = cur .. add;
    end
    lines[#lines + 1] = cur;
    return lines;
end

--- The chat lines of a post (the same for every channel).
local function post_lines(r)
    local lines = {};
    local function out(line) lines[#lines + 1] = line; end
    local me = raid.my_name() or '?';
    local count, used = 0, {};
    for p = 1, data.MAX_PARTIES do
        for s = 1, data.SLOTS do
            if r.assign[p][s].name ~= '' then count = count + 1; used[p] = true; end
            if r.comp[p].slots[s] ~= '' then used[p] = true; end
        end
    end
    local np = 0; for _ in pairs(used) do np = np + 1; end
    local sb = raid.standby();
    local oh = raid.members_of(OH);
    local oa = raid.members_of(OA);
    local un = raid.unassigned();
    out(('[RR:POST:%s:%s] Assignments: %d in %d parties, %d outside heal, %s%d standby. No addon? /tell %s !rr')
        :format(r.id, me, count, np, #oh, #oa > 0 and (#oa .. ' outside add, ') or '', #sb, me));
    for p = 1, data.MAX_PARTIES do
        if used[p] then
            for _, line in ipairs(party_lines(r, p)) do out(line); end
        end
    end
    if #sb > 0 then
        for _, line in ipairs(party_lines(r, SB)) do out(line); end
    end
    if #oh > 0 then
        for _, line in ipairs(party_lines(r, OH)) do out(line); end
    end
    if #oa > 0 then
        for _, line in ipairs(party_lines(r, OA)) do out(line); end
    end
    if #un > 0 then
        for _, line in ipairs(una_lines(r, un)) do out(line); end
    end
    return lines;
end

--- Who a post tells their assignment (Settings: Also tell each member), not yourself.
local function post_tells(r)
    local me, mode, out = raid.my_name(), raid.post_set().tells and 'all' or store.me.cfg.tells, {};
    if mode == 'off' then return out; end
    local ally = raid.alliance();
    for _, party in ipairs(r.assign) do
        for _, c in ipairs(party) do
            if c.name ~= '' and c.name ~= me and needs_tell(r, c.name, mode, ally) then out[#out + 1] = c.name; end
        end
    end
    return out;
end

--- What Post assignments would send: { chans = { names }, lines, tells = { names }, mode,
--- leads = { { name, title, n } } }.
function raid.post_plan()
    local r = raid.get();
    if r == nil then return nil; end
    local set, chans = raid.post_set(), {};
    for _, k in ipairs(POST_KEYS) do if set[k] and CHANNEL_CMD[k] then chans[#chans + 1] = CHANNEL_NAME[k]; end end
    local leads = {};
    for p = 1, data.LAST do
        local lead = raid.can_lead(p) and raid.party_leader(p) or nil;
        if lead then
            local n = #raid.members_of(p) - 1;
            if n > 0 then leads[#leads + 1] = { name = lead, title = party_title(r, p), n = n }; end
        end
    end
    return { chans = chans, lines = #post_lines(r), tells = post_tells(r), leads = leads,
             mode = set.tells and 'tells' or store.me.cfg.tells };
end

--- Posts the assignments to each picked channel, and tells members as the settings say.
function raid.post()
    local r = raid.get();
    if r == nil then return; end
    local set = raid.post_set();
    for _, m in pairs(r.roster) do m.missed = nil; end
    local lines = post_lines(r);
    for _, k in ipairs(POST_KEYS) do   -- every line to one channel, then the next channel
        if set[k] and CHANNEL_CMD[k] then
            if k == 'p' then check_reach('p'); end
            for _, line in ipairs(lines) do send(CHANNEL_CMD[k] .. ' ' .. line); end
        end
    end
    for _, name in ipairs(post_tells(r)) do raid.tell_assignment(name); end
    local nl = raid.tell_leaders();
    for _, m in pairs(r.roster) do m.ack = false; end
    r.posted = true;
    r.snap = snapshot(r);
    store.save();
    own_assignment(r);   -- your own pop-up (no tell to yourself; a tells-only post has no chat echo)
    say(('Assignments posted to %s%s.'):format(raid.post_target(),
        nl > 0 and (', and %d party leader%s told who to invite'):format(nl, nl == 1 and '' or 's') or ''));
    local people, tells = start_batch('Assignment tells', { YOU = true, STB = true, LDR = true });
    if people > 0 then
        local gap = math.max(MIN_GAP, tonumber(store.me.cfg.delay) or 2.5);
        say(('Assignment tells sending (%d to %d people, about %d s after the chat lines).'):format(tells, people, math.ceil(tells * gap)));
    end
end

--------------------------------------------------------------------------------
-- Changes since the post: the board is snapshotted when posted (r.snap); anything different after
-- that (someone moved, a new job or subjob, taken off, a new party leader) is a change, and Post
-- changes tells only the people it touches.
--------------------------------------------------------------------------------
local function place(p)
    if p == SB then return 'Standby'; end
    if p == OH then return 'Outside Heal'; end
    if p == OA then return 'Outside Add'; end
    return 'Party ' .. tostring(p);
end

snapshot = function (r)
    local snap = { cells = {}, leads = {} };
    for p, party in ipairs(r.assign) do
        for s, c in ipairs(party) do
            if c.name ~= '' then snap.cells[c.name] = { p = p, s = s, job = c.job or '', sub = c.sub or '' }; end
        end
    end
    for p = 1, data.LAST do
        if raid.can_lead(p) then snap.leads[tostring(p)] = raid.party_leader(p) or ''; end
    end
    return snap;
end

--- What changed since the post: { { name, what, me } } by name (you too: your own pop-up is updated, no
--- tell), and the parties touched { [p] = true }.
--- Empty before the first post.
function raid.changes()
    local r = raid.get();
    local out, parties = {}, {};
    if r == nil or not r.posted then return out, parties; end
    local old = rawget(r, 'snap');
    if type(old) ~= 'table' or type(rawget(old, 'cells')) ~= 'table' then return out, parties; end
    local now = snapshot(r);
    local me = raid.my_name();
    local seen = {};
    local function add(name, what)
        if not seen[name] then seen[name] = true; out[#out + 1] = { name = name, what = what, me = (name == me) }; end
    end
    local function cell_of(snap, name)
        local c = rawget(snap.cells, name);
        return type(c) == 'table' and c or nil;
    end
    for name, c in pairs(now.cells) do
        local o = cell_of(old, name);
        if o == nil then
            add(name, ('now in %s on %s'):format(place(c.p), data.job_sub(c.job, c.sub)));
            parties[c.p] = true;
        elseif o.p ~= c.p then
            add(name, ('%s to %s, on %s'):format(place(o.p), place(c.p), data.job_sub(c.job, c.sub)));
            parties[o.p], parties[c.p] = true, true;
        elseif o.job ~= c.job or o.sub ~= c.sub then
            add(name, ('%s to %s'):format(data.job_sub(o.job, o.sub), data.job_sub(c.job, c.sub)));
        end
    end
    for name, o in pairs(old.cells) do
        if type(o) == 'table' and now.cells[name] == nil then
            add(name, 'taken out of ' .. place(o.p));
            parties[o.p] = true;
        end
    end
    -- a new (or no) party leader: the whole party hears it again
    for p = 1, data.LAST do
        if raid.can_lead(p) then
            local key = tostring(p);
            -- (read back from the saved file, the key may come back as a number)
            local was = type(old.leads) == 'table' and (rawget(old.leads, key) or rawget(old.leads, p)) or '';
            if type(was) ~= 'string' then was = ''; end
            local lead = now.leads[key] or '';
            if was ~= lead then
                parties[p] = true;
                for _, name in ipairs(raid.members_of(p)) do
                    add(name, lead ~= '' and ('party leader is now ' .. lead) or (place(p) .. ' has no party leader now'));
                end
            end
        end
    end
    -- a party leader whose party changed gets the new invite list
    for p in pairs(parties) do
        local lead = raid.can_lead(p) and raid.party_leader(p) or nil;
        if lead then add(lead, 'their party changed: new invite list'); end
    end
    table.sort(out, function (a, b) return a.name < b.name; end);
    return out, parties;
end

--- The leader's own assignment, straight from the board: there is no tell to yourself, and a post with
--- tells only has no chat echo to read it from.
own_assignment = function (r)
    local me = raid.my_name();
    if me == nil or r.roster[me] == nil then return; end
    local m = raid.mine();
    if m == nil or m.id ~= r.id then
        m = { id = r.id, leader = me, fight = r.fight, parties = {}, unassigned = {}, t = os.time(), acked = false };
        store.me.mine = m;
    end
    m.parties = type(m.parties) == 'table' and m.parties or {};
    m.acked = false;
    local p, _, c = raid.slot_of(me);
    m.party, m.job, m.sub, m.standby, m.label, m.unassigned_me = nil, nil, nil, nil, nil, nil;
    m.party_leader, m.invite = nil, nil;
    if p == SB then
        for i, n in ipairs(raid.standby()) do if n == me then m.standby = i; end end
        m.job, m.sub = c.job, c.sub or '';
    elseif p then
        m.party, m.job, m.sub = p, c.job, c.sub or '';
        m.label = (p == OH and 'Outside Heal') or (p == OA and 'Outside Add') or clean(r.comp[p].label or '', 20);
        local list = {};
        for _, cc in ipairs(r.assign[p]) do
            if cc.name ~= '' then list[#list + 1] = { name = cc.name, job = cc.job, sub = cc.sub or '' }; end
        end
        m.parties[tostring(p)] = { label = m.label or '', members = list };
        m.party_leader = raid.can_lead(p) and raid.party_leader(p) or nil;
    else
        m.unassigned_me = true;
    end
    assignment_came();
    store.save();
    if raid.events.on_assigned then raid.events.on_assigned(m); end
end

--- The chat lines Post changes sends: the [RR:ASG] lines of each party that changed, then Unassigned, so
--- members' copy of the whole board (and a party leader's invite list) stays the same as the leader's.
--- No [RR:POST] line: that would start a fresh assignment on the members' side.
local function change_lines(r, parties)
    local lines = {};
    for p = 1, data.LAST do
        if parties[p] then
            for _, line in ipairs(party_lines(r, p)) do lines[#lines + 1] = line; end
        end
    end
    if next(parties) ~= nil then
        for _, line in ipairs(una_lines(r, raid.unassigned())) do lines[#lines + 1] = line; end
    end
    return lines;
end

--- What Post changes sends to chat: the channel names and how many lines each.
function raid.change_plan()
    local r = raid.get();
    if r == nil then return {}, 0; end
    local _, parties = raid.changes();
    local set, chans = raid.post_set(), {};
    for _, k in ipairs(POST_KEYS) do if set[k] and CHANNEL_CMD[k] then chans[#chans + 1] = CHANNEL_NAME[k]; end end
    return chans, #change_lines(r, parties);
end

--- Tells only the people a change touched: their new assignment (or that they are off the board),
--- and the party leader tells of the parties touched. The parties that changed are sent again to the
--- post's channels too (members keep a copy of the whole board). Returns how many people.
function raid.post_changes()
    local r = raid.get();
    if r == nil then return 0; end
    local ch, parties = raid.changes();
    if #ch == 0 then return 0; end
    local set = raid.post_set();
    local lines = change_lines(r, parties);
    for _, k in ipairs(POST_KEYS) do
        if set[k] and CHANNEL_CMD[k] then
            if k == 'p' then check_reach('p'); end
            for _, line in ipairs(lines) do send(CHANNEL_CMD[k] .. ' ' .. line); end
        end
    end
    local leaders = {};
    for p in pairs(parties) do leaders[p] = true; end
    for _, c in ipairs(ch) do
        if c.me then
            own_assignment(r);
        elseif raid.slot_of(c.name) then
            raid.tell_assignment(c.name);
        else
            tell(c.name, ('[RR:OUT:%s] You are no longer on the board for %s.'):format(r.id, clean(r.fight or 'the raid', 30)));
        end
        local m = r.roster[c.name];
        if m then m.ack = false; m.missed = nil; end
    end
    raid.tell_leaders(leaders);
    r.snap = snapshot(r);
    store.save();
    local people, tells = start_batch('Changed assignment tells', { YOU = true, STB = true, LDR = true, OUT = true });
    local gap = math.max(MIN_GAP, tonumber(store.me.cfg.delay) or 2.5);
    say(('Changes posted: %d tell%s to %d people (about %d s).'):format(tells, tells == 1 and '' or 's', people, math.ceil(tells * gap)));
    return #ch;
end

--- Who still needs their assignment after a post: their tell bounced (offline or zoning), or they have
--- the addon and have not confirmed. Players without the addon cannot confirm, so they only count when
--- their tell bounced. Everyone with a slot (parties, standby, outside heal), never yourself.
function raid.unconfirmed()
    local r = raid.get();
    local out = {};
    if r == nil or not r.posted then return out; end
    local me = raid.my_name();
    for _, party in ipairs(r.assign) do
        for _, c in ipairs(party) do
            local m = c.name ~= '' and r.roster[c.name];
            if m and c.name ~= me and not m.ack and (m.missed or m.addon) then out[#out + 1] = c.name; end
        end
    end
    table.sort(out);
    return out;
end

--- Tells their assignment again to everyone raid.unconfirmed() lists. Returns how many.
function raid.resend()
    local r = raid.get();
    if r == nil then return 0; end
    local n = 0;
    for _, name in ipairs(raid.unconfirmed()) do
        r.roster[name].missed = nil;      -- set again if this tell bounces too
        if raid.tell_assignment(name) then n = n + 1; end
    end
    store.save();
    if n > 0 then say(('Sending %d assignment%s again (one every %.1f s).'):format(n, n == 1 and '' or 's',
        math.max(MIN_GAP, tonumber(store.me.cfg.delay) or 2.5)));
    else say('Everyone has confirmed: nothing to send.'); end
    return n;
end

function raid.tell_assignment(name)
    local r = raid.get();
    if r == nil or name == raid.my_name() then return false; end
    local p, _, c = raid.slot_of(name);
    if p == nil then return false; end
    if p == SB then
        for i, n in ipairs(raid.standby()) do
            if n == name then
                local js = data.job_sub(c.job, c.sub);
                tell(name, ('[RR:STB:%s:%d:%s:%s] You are standby number %d on %s. Stay ready to fill in.')
                    :format(r.id, i, c.job, c.sub or '', i, js));
                return true;
            end
        end
        return false;
    end
    local js = data.job_sub(c.job, c.sub);
    if p == OH then
        tell(name, ('[RR:YOU:%s:%d:%s:%s] You are Outside Heal on %s. Stay out of the alliance.')
            :format(r.id, p, c.job, c.sub or '', js));
        return true;
    end
    if p == OA then
        tell(name, ('[RR:YOU:%s:%d:%s:%s] You are Outside Add on %s. Stay out of the alliance.')
            :format(r.id, p, c.job, c.sub or '', js));
        return true;
    end
    tell(name, ('[RR:YOU:%s:%d:%s:%s] You are Party %d (%s) on %s.')
        :format(r.id, p, c.job, c.sub or '', p, clean(r.comp[p].label, 20), js));
    return true;
end

--------------------------------------------------------------------------------
-- Leader: the zerg plan. Bard n and corsair n are team n: each team starts in party 1, does its
-- two songs / two rolls, drops, and joins party 2, then party 3; then stays there or leaves.
-- Step s: team t is in party s - t + 1, so each party sees all three teams, one after another.
--------------------------------------------------------------------------------
function raid.zerg()
    local r = raid.get();
    if r == nil then return nil; end
    if r.zerg == nil then
        local z = { brd = {}, cor = {} };
        for i = 1, data.ZERG_TEAMS do
            local b, c = data.ZERG_DEFAULT.brd[i], data.ZERG_DEFAULT.cor[i];
            z.brd[i] = { name = '', a = b[1], b = b[2], stay = true };
            z.cor[i] = { name = '', a = c[1], b = c[2], stay = true };
        end
        r.zerg = z;
    end
    return r.zerg;
end

function raid.zerg_reset()
    local r = raid.get();
    if r == nil then return; end
    local names = {};
    if r.zerg then
        for _, k in ipairs({ 'brd', 'cor' }) do
            names[k] = {};
            for i, e in ipairs(r.zerg[k]) do names[k][i] = e.name; end
        end
    end
    r.zerg = nil;
    local z = raid.zerg();
    for _, k in ipairs({ 'brd', 'cor' }) do
        for i, e in ipairs(z[k]) do e.name = (names[k] and names[k][i]) or ''; end
    end
    store.save();
end

local function zerg_line(r, role, i)
    local z = raid.zerg();
    local e = (role == 'B') and z.brd[i] or z.cor[i];
    if e == nil or e.name == '' then return nil; end
    return ('[RR:ZRG:%s:%s:%s%d] %s %s %s + %s; P1>P2>P3; then %s'):format(r.id, raid.my_name() or '?', role, i, e.name,
        role == 'B' and 'sings' or 'rolls', e.a, e.b, e.stay and 'stays' or 'leaves');
end

local function zerg_header(r)
    return ('[RR:ZRG:%s:%s:H] Zerg: teams rotate P1>P2>P3. Party leaders: keep 2 spots, invite Team 1, 2, then 3.')
        :format(r.id, raid.my_name() or '?');
end

--- Posts the zerg plan to the chat channel; tells each bard and corsair their part (as Settings say).
function raid.zerg_post()
    local r = raid.get();
    if r == nil then return; end
    local me = raid.my_name();
    check_reach();
    to_channel(zerg_header(r));
    for i = 1, data.ZERG_TEAMS do
        for _, role in ipairs({ 'B', 'C' }) do
            local line = zerg_line(r, role, i);
            if line then to_channel(line); end
        end
    end
    local mode = store.me.cfg.tells;
    if mode ~= 'off' then
        local z = raid.zerg();
        local ally = raid.alliance();
        for i = 1, data.ZERG_TEAMS do
            for _, role in ipairs({ 'B', 'C' }) do
                local e = (role == 'B') and z.brd[i] or z.cor[i];
                if e.name ~= '' and e.name ~= me and needs_tell(r, e.name, mode, ally) then raid.zerg_tell(role, i); end
            end
        end
    end
    say('Zerg plan posted.');
end

--- Tells one bard (role 'B') or corsair ('C') their part.
function raid.zerg_tell(role, i)
    local r = raid.get();
    if r == nil then return false; end
    local line = zerg_line(r, role, i);
    if line == nil then return false; end
    local z = raid.zerg();
    local e = (role == 'B') and z.brd[i] or z.cor[i];
    if e.name == raid.my_name() then return false; end
    tell(e.name, line);
    return true;
end

--------------------------------------------------------------------------------
-- Member side
--------------------------------------------------------------------------------
function raid.mine()
    return store.me and store.me.mine or nil;
end

--- Member: jobs sent and no assignment back yet: { leader, id, t } (or nil). The old assignment is
--- not shown meanwhile. Cleared by the next post or assignment tell; forgotten after 6 hours.
function raid.waiting()
    local w = store.me and rawget(store.me, 'waiting');
    if type(w) ~= 'table' then return nil; end
    if os.time() - (tonumber(rawget(w, 't')) or 0) > 6 * 3600 then store.me.waiting = nil; return nil; end
    return w;
end

local function waiting_for(leader, id)
    store.me.waiting = { leader = leader, id = id or '*', t = os.time() };
end

assignment_came = function ()
    if store.me and rawget(store.me, 'waiting') ~= nil then store.me.waiting = nil; end
end

--- Answers a raid check with the saved jobs.
function raid.reply(p)
    p = p or raid.pending;
    if p == nil then return; end
    raid.pending = nil;
    local jobs = store.me.jobs;
    if #jobs == 0 then warn('You have no jobs saved yet: open /roles and pick them on My Jobs.'); return; end
    local me = raid.my_name() or '?';
    if p.leader == me then
        raid.add_self();
        store.save();
        return;
    end
    raid.send_jobs(p.leader, p.id);
end

-- The sign-up lines: [RR:REG:<id>:<me>:i/n] WHM.B/SCH/RDM ... ('*' = whatever raid the leader is running)
local function reg_lines(id)
    local me = raid.my_name() or '?';
    local parts = data.signup_chunks(store.me.jobs, store.me.subs, store.me.gear, 64);
    local out = {};
    local pair = raid.my_pair();
    for i, part in ipairs(parts) do out[i] = ('[RR:REG:%s:%s:%d/%d:v%s:%s] %s'):format(id or '*', me, i, #parts, data.VERSION, pair, part); end
    return out;
end

--- Sends the saved jobs to a leader by tell (no raid check needed: their running raid takes it).
function raid.send_jobs(leader, id)
    leader = cap(leader);
    if #store.me.jobs == 0 then warn('You have no jobs saved yet: pick them on My Jobs.'); return false; end
    if leader == '' then warn('Type the raid leader\'s name first.'); return false; end
    if leader == raid.my_name() then
        raid.add_self();
        waiting_for(leader, id);   -- your own assignment shows when you post
        store.save();
        say('You are the leader: your own jobs are on your board.');
        return true;
    end
    -- a send already going to this leader: drop its unsent tells, this one replaces it
    for k = #queue, 1, -1 do
        local to = queue[k]:match('^/tell (%S+) %[RR:REG:');
        if to and cap(to) == leader then table.remove(queue, k); end
    end
    local lines = reg_lines(id);
    for _, line in ipairs(lines) do tell(leader, line); end
    store.me.last_reply = { id = id or '*', leader = leader, t = os.time(), n = #lines };
    waiting_for(leader, id);
    store.save();
    local n = #lines;
    local resent = (await and await.leader == leader and await.resend_of) and (await.resent or 0) or 0;
    await = { leader = leader, id = id or '*', n = n, sent = 0, jobs = #store.me.jobs, state = 'sending', resent = resent };
    await_event();
    tell_note(false, leader, ('[Raid Roles] my %d job%s, gear and subjobs%s'):format(#store.me.jobs,
        #store.me.jobs == 1 and '' or 's', n > 1 and (' (' .. n .. ' tells)') or ''));
    return true;
end

--- Posts the saved jobs in party chat: everyone reads them, and a leader's addon in the party registers them.
function raid.post_jobs_party()
    if #store.me.jobs == 0 then warn('You have no jobs saved yet: pick them on My Jobs.'); return false; end
    local m, p = raid.mine(), raid.pending;
    local id = (p and p.id) or (m and m.id) or '*';
    local lines = reg_lines(id);
    for _, line in ipairs(lines) do send('/p ' .. line); end
    await = { leader = nil, party = true, id = id, n = #lines, sent = 0, jobs = #store.me.jobs, state = 'sending', resent = 0 };
    waiting_for(p and p.leader or (m and m.leader) or nil, id);
    store.save();
    await_event();
    say(('Posting your %d job%s in party chat.'):format(#store.me.jobs, #store.me.jobs == 1 and '' or 's'));
    return true;
end

--- The leader we last heard from: a raid check waiting, the last assignment, or the last one we answered.
function raid.known_leader()
    local p, m, lr = raid.pending, raid.mine(), store.me and store.me.last_reply;
    if p and p.leader then return p.leader, p.id; end
    if m and m.leader then return m.leader, m.id; end
    if lr and lr.leader then return lr.leader, lr.id; end
    return nil;
end

function raid.ack()
    local m = raid.mine();
    if m == nil or m.leader == nil then return; end
    if m.leader ~= raid.my_name() then
        tell(m.leader, ('[RR:ACK:%s:%s:v%s] Ready: %s on %s'):format(m.id, raid.my_name() or '?', data.VERSION,m.standby and ('standby #' .. m.standby) or (m.party == OH and 'outside heal') or (m.party == OA and 'outside add') or ('party ' .. tostring(m.party or '?')), data.job_sub(m.job or '?', m.sub)));
    end
    if m.leader ~= raid.my_name() then tell_note(false, m.leader, '[Raid Roles] role confirmed'); end
    if m.leader == raid.my_name() then   -- your own raid: no tell, just your row on the board
        local r = raid.get();
        local me = r and r.roster[raid.my_name()];
        if me and r.id == m.id then me.ack = true; end
    end
    m.acked = true;
    store.save();
end

local function on_poll(id, leader, fight, nudge)
    leader = cap(leader);
    if leader == raid.my_name() then return; end
    local cfg = store.me.cfg;
    local p = { id = id, leader = leader, fight = fight, nudge = nudge };
    if cfg.poll_reply == 'off' then
        say(('%s started a raid check (replies are off).'):format(leader));
        return;
    end
    if cfg.poll_reply == 'auto' and #store.me.jobs > 0 then
        raid.reply(p);
        return;
    end
    raid.pending = p;
    say(('%s started a raid check.'):format(leader));
    if raid.events.on_poll then raid.events.on_poll(p); end
end

local function on_post(id, leader, fight)
    assignment_came();
    store.me.mine = { id = id, leader = cap(leader), fight = fight, parties = {}, unassigned = {}, t = os.time(), acked = false };
    store.save();
end

local function on_asg(id, pnum, cont, body)
    local m = raid.mine();
    if m == nil or m.id ~= id then return; end
    local me = raid.my_name();
    local key = tostring(pnum);
    local party = m.parties[key];
    if party == nil or not cont then
        party = { label = '', members = {} };
        m.parties[key] = party;
    end
    local rest = body;
    if not cont then
        m.board_stale = nil;   -- a fresh copy of a party: the board is current again
        local label, after = body:match('^%s*([^:]*):(.*)$');
        if label then party.label, rest = label, after; end
    end
    for item in rest:gmatch('[^,]+') do
        item = item:gsub('^%s+', ''):gsub('%s+$', '');
        local open = item:match('^%?(%S+)$');
        if open then
            party.members[#party.members + 1] = { name = '', job = open };
        else
            local name, js = item:match('^(%a+)%s+(%S+)$');
            if name then
                name = cap(name);
                local job, sub = js:match('^(%a+)/(%a+)$');
                job, sub = job or js, sub or '';
                party.members[#party.members + 1] = { name = name, job = job, sub = sub };
                if name == me and pnum == SB then
                    m.party, m.job, m.sub, m.label, m.standby, m.unassigned_me = nil, job, sub, party.label, #party.members, nil;
                    if raid.events.on_assigned then raid.events.on_assigned(m); end
                elseif name == me then
                    m.party, m.job, m.sub, m.label, m.standby, m.unassigned_me = pnum, job, sub, party.label, nil, nil;
                    if raid.events.on_assigned then raid.events.on_assigned(m); end
                end
            end
        end
    end
    store.save();
end

local function on_sby(id, cont, body)
    local m = raid.mine();
    if m == nil or m.id ~= id then return; end
    if not cont then m.standby_list = {}; end
    m.standby_list = m.standby_list or {};
    local rest = body:gsub('^%s*Standby:', '');
    local me = raid.my_name();
    for item in rest:gmatch('[^,]+') do
        local name = cap(item);
        if name ~= '' then
            m.standby_list[#m.standby_list + 1] = name;
            if name == me then
                m.standby, m.party, m.job, m.sub = #m.standby_list, nil, nil, nil;
                if raid.events.on_assigned then raid.events.on_assigned(m); end
            end
        end
    end
    store.save();
end

local function on_una(id, cont, body)
    local m = raid.mine();
    if m == nil or m.id ~= id then return; end
    if not cont or m.unassigned == nil then m.unassigned = {}; end
    local rest = body:gsub('^%s*Unassigned:', '');
    local me = raid.my_name();
    for item in rest:gmatch('[^,]+') do
        local name = cap(item);
        if name ~= '' then
            m.unassigned[#m.unassigned + 1] = name;
            if name == me and m.party == nil and m.standby == nil then
                m.unassigned_me = true;
                if raid.events.on_assigned then raid.events.on_assigned(m); end
            end
        end
    end
    store.save();
end

--- Everyone named in my copy of the whole board.
local function party_names_in(m)
    local out = {};
    for _, party in pairs(type(m.parties) == 'table' and m.parties or {}) do
        for _, x in ipairs(type(party) == 'table' and type(party.members) == 'table' and party.members or {}) do
            if type(x) == 'table' and (x.name or '') ~= '' then out[#out + 1] = x.name; end
        end
    end
    return out;
end

--- A YOU / STB tell said where I am now: make my own line in the copy of the whole board agree (taken
--- out of other parties, put in this one). When it did not agree, the leader changed the board without
--- sending it to chat again (an older leader's Post changes), so the rest of the copy may be old too.
local function fix_own_entry(m, p, job, sub, n)
    local me = raid.my_name();
    if me == nil or p == nil then return; end
    if type(m.parties) ~= 'table' then m.parties = {}; end
    local key, found, stale = tostring(p), false, false;
    for k, party in pairs(m.parties) do
        local list = type(party) == 'table' and party.members;
        if type(list) == 'table' then
            for i = #list, 1, -1 do
                local x = list[i];
                if type(x) == 'table' and x.name == me then
                    if tostring(k) == key and not found then
                        found = true;
                        if (x.job or '') ~= (job or '') or (x.sub or '') ~= (sub or '') then
                            x.job, x.sub = job or x.job, sub or x.sub;
                        end
                    else
                        table.remove(list, i);
                        stale = true;
                    end
                end
            end
        end
    end
    if not found then
        local party = m.parties[key];
        if type(party) ~= 'table' then
            party = { label = (p == SB and 'Standby') or m.label or '', members = {} };
            m.parties[key] = party;
        end
        party.members = type(party.members) == 'table' and party.members or {};
        local at = #party.members + 1;
        if n and n >= 1 and n < at then at = n; end
        table.insert(party.members, at, { name = me, job = job or '', sub = sub or '' });
        stale = true;   -- (only counts when others are in the copy: see below)
    end
    if stale and (#party_names_in(m) > 1) then m.board_stale = true; end
end

local function on_stb(id, leader, n, job, sub, body)
    assignment_came();
    local m = raid.mine();
    if m == nil or m.id ~= id then
        m = { id = id, leader = cap(leader), fight = body:match('^%s*(.-):') or 'Raid', parties = {}, t = os.time(), acked = false };
        store.me.mine = m;
    end
    m.standby, m.party, m.unassigned_me = tonumber(n) or 1, nil, nil;
    m.job, m.sub = (job ~= '' and job or nil), sub or '';
    pcall(fix_own_entry, m, SB, m.job, m.sub, m.standby);
    store.save();
    if raid.events.on_assigned then raid.events.on_assigned(m); end
end

local function on_you(id, leader, pnum, job, sub, body)
    assignment_came();
    local m = raid.mine();
    if m == nil or m.id ~= id then
        m = { id = id, leader = cap(leader), fight = body:match('^%s*(.-):') or 'Raid', parties = {}, t = os.time(), acked = false };
        store.me.mine = m;
    end
    m.party, m.job, m.sub, m.standby, m.unassigned_me = pnum, job, sub or '', nil, nil;
    if pnum == OH then m.label = 'Outside Heal'; end
    if pnum == OA then m.label = 'Outside Add'; end
    m.label = body:match('%((.-)%)') or m.label;
    pcall(fix_own_entry, m, pnum, job, sub or '');
    store.save();
    if raid.events.on_assigned then raid.events.on_assigned(m); end
end

--------------------------------------------------------------------------------
-- Leader: answers from members (tags) and players without the addon (the bot)
--------------------------------------------------------------------------------
local bot_last = {};

local function bot(sender, text)
    local r = raid.get();
    if r == nil or not store.me.cfg.bot then return; end
    local now = os.clock();
    if bot_last[sender] and now - bot_last[sender] < 4 then return; end
    bot_last[sender] = now;
    local arg = text:gsub('^%s*!rr%s*', '');
    local low = arg:lower();
    if low == 'help' or low == '?' or low == 'format' then
        -- two tells: one tell is cut off after 128 characters
        tell(sender, ('[RR] Sign up: /tell %s !rr WHM.B/SCH/RDM BLM.G/WHM  (jobs you can play, best first)'):format(raid.my_name() or 'me'));
        tell(sender, '[RR] After each job: .B .G .T = BIS GOOD TEMU gear, then /subjobs. Send "!rr" alone to see your assignment.');
        return;
    end
    local jobs, subs, gear = data.parse_signup(arg);
    if #jobs > 0 then
        raid.register(sender, jobs, 'tell', false, subs, gear);
        tell_note(true, sender, ('[Raid Roles] signed up with %d job%s (see Roll Call)'):format(#jobs, #jobs == 1 and '' or 's'));
        tell(sender, ('[RR] Got it: %s. Thanks!'):format(data.signup_text(jobs, subs, gear)):sub(1, 120));
        return;
    end
    if r.posted and raid.tell_assignment(sender) then
        return;
    elseif r.roster[sender] then
        tell(sender, ('[RR] You are signed up with %s. Assignments are not out yet.'):format(data.signup_text(r.roster[sender].jobs, r.roster[sender].subs, r.roster[sender].gear)):sub(1, 120));
    else
        tell(sender, '[RR] Not signed up yet: /tell me "!rr WHM/SCH BLM/WHM" (jobs you can play, best first, /subjobs after each).');
    end
end

local reg_parts = {};   -- a sign-up arriving in several tells: name -> { jobs, subs, gear }

--- A version field ('v1.1.0') -> '1.1.0'; nil for copies that did not send one (before 1.1.0).
local function ver_of(field)
    return field and field:match('^v(%d+[%.%d]*)$') or nil;
end

--- The leader remembers each member's version (shown in Roll Call).
local function note_ver(name, ver)
    local r = raid.get();
    local m = r and r.roster[name];
    if m and ver then m.ver = ver; end
end

local function on_reg(id, name, part, body, ver, pair)
    local r = raid.get();
    if r == nil or (r.id ~= id and id ~= '*') then return; end
    name = cap(name);
    if name == raid.my_name() then return; end
    local i, n = (part or ''):match('^(%d+)/(%d+)$');
    i, n = tonumber(i) or 1, tonumber(n) or 1;
    local jobs, subs, gear = data.parse_signup(body);
    local acc = reg_parts[name];
    if i == 1 or acc == nil then acc = { jobs = {}, subs = {}, gear = {}, seen = {} }; reg_parts[name] = acc; end
    acc.seen[i] = true;
    for _, j in ipairs(jobs) do
        acc.jobs[#acc.jobs + 1] = j;
        acc.subs[j] = subs[j];
        acc.gear[j] = gear[j];
    end
    if #acc.jobs == 0 then return; end
    -- pair: '' = no main / alt; no field at all (an older copy) = keep what is known (the leader may have linked them)
    raid.register(name, store.copy(acc.jobs), 'addon', true, store.copy(acc.subs), store.copy(acc.gear), pair);
    local m = r.roster[name];
    if m then m.ver = ver or '1.0.0'; store.save(); end   -- no version field: a copy from before 1.1.0
    local sv = raid.saved()[name];
    if sv then sv.ver = ver or '1.0.0'; end
    if i >= n then
        tell_note(true, name, ('[Raid Roles] signed up with %d job%s (see Roll Call)'):format(#acc.jobs, #acc.jobs == 1 and '' or 's'));
        -- tell them how many of their tells arrived (copies from 1.4.0 show it; older ones ignore GOT)
        local got, missing = 0, {};
        for k = 1, n do if acc.seen[k] then got = got + 1; else missing[#missing + 1] = tostring(k); end end
        tell(name, ('[RR:GOT:%s:%s:%d/%d:%s:v%s] %s'):format(r.id, name, got, n, table.concat(missing, '.'), data.VERSION,
            got >= n and ('Got all %d of your tells: %d job%s on the board.'):format(n, #acc.jobs, #acc.jobs == 1 and '' or 's')
                      or ('Got %d of your %d tells: missing part %s.'):format(got, n, table.concat(missing, ', '))));
        reg_parts[name] = nil;
    end
end

local function on_ack(id, name, ver)
    local r = raid.get();
    if r == nil or r.id ~= id then return; end
    local m = r.roster[cap(name)];
    if m then
        m.ack = true;
        note_ver(cap(name), ver);
        store.save();
        tell_note(true, cap(name), '[Raid Roles] role confirmed');
    end
end

--- Member: taken off the board after the post ([RR:OUT]).
local function on_out(from, id, body)
    local m = raid.mine();
    if m == nil or m.id ~= id then return; end
    assignment_came();
    m.party, m.job, m.sub, m.standby, m.label = nil, nil, nil, nil, nil;
    m.party_leader, m.invite, m.unassigned_me = nil, nil, true;
    store.save();
    tell_note(true, cap(from), '[Raid Roles] ' .. (body or ''):gsub('^%s+', ''));
    if raid.events.on_assigned then raid.events.on_assigned(m); end
end

--- Member: the leader ended the raid ([RR:END]): its assignment, waiting box and raid check go.
local function on_end(from, id, body)
    from = cap(from);
    local hit = false;
    local m = raid.mine();
    if m and m.id == id and cap(m.leader or '') == from then store.me.mine = nil; hit = true; end
    local w = raid.waiting();
    if w and cap(w.leader or '') == from and (w.id == id or w.id == '*') then store.me.waiting = nil; hit = true; end
    if raid.pending and raid.pending.id == id then raid.pending = nil; hit = true; end
    if not hit then return; end
    store.save();
    tell_note(true, from, '[Raid Roles] ' .. (body or ''):gsub('^%s+', ''));
    if raid.events.on_ended then raid.events.on_ended(); end
end

--- Member: who leads my party ([RR:LDR]). The leader is told who to invite; the rest, who invites them.
local function on_ldr(from, id, pnum, lead, body)
    local m = raid.mine();
    if m == nil or (m.id ~= id) then
        m = m or { id = id, leader = cap(from), parties = {}, t = os.time(), acked = false };
        m.id = id;
        store.me.mine = m;
    end
    lead = cap(lead);
    m.party_leader = lead;
    m.lead_party = tonumber(pnum);
    if lead == raid.my_name() then
        local list = (body or ''):match('invite%s+(.-)%.?%s*$') or '';
        m.invite = {};
        for n in list:gmatch('%a+') do m.invite[#m.invite + 1] = cap(n); end
    else
        m.invite = nil;
    end
    store.save();
    tell_note(true, cap(from), '[Raid Roles] ' .. (body or ''):gsub('^%s+', ''));
    if raid.events.on_assigned then raid.events.on_assigned(m); end
end

--- Member: the leader confirms how many of our sign-up tells arrived.
local function on_got(from, name, part, missing)
    local a = await;
    if a == nil or cap(name) ~= raid.my_name() then return; end
    if a.state ~= 'sending' and a.state ~= 'waiting' and a.state ~= 'timeout' then return; end
    from = cap(from);
    if a.leader and from ~= a.leader then return; end
    local got, n = (part or ''):match('^(%d+)/(%d+)$');
    got, n = tonumber(got) or 0, tonumber(n) or a.n;
    a.got, a.from = got, from;
    if got >= n then
        a.state = 'done';
        local lr = store.me.last_reply;
        if lr then lr.confirmed = os.time(); lr.got = got; lr.n = n; if lr.leader == nil or a.party then lr.leader = from; end end
        store.save();
        tell_note(true, from, ('[Raid Roles] got all %d of your tells: your %d job%s are on the board'):format(n, a.jobs, a.jobs == 1 and '' or 's'));
        say(('Done: %s got all %d tells. Your %d job%s are on their raid board.'):format(from, n, a.jobs, a.jobs == 1 and '' or 's'));
    elseif (a.resent or 0) < 1 and a.leader then
        warn(('%s got %d of %d tells (missing part %s): sending them all again.'):format(from, got, n, (missing or ''):gsub('%.', ', ')));
        a.resend_of = true;
        a.resent = (a.resent or 0) + 1;
        raid.send_jobs(a.leader, a.id ~= '*' and a.id or nil);
        return;
    else
        a.state, a.missing = 'partial', missing;
        warn(('%s got only %d of %d tells (missing part %s). Try sending again.'):format(from, got, n, (missing or ''):gsub('%.', ', ')));
    end
    await_event();
end

--- Zerg lines: the whole plan is kept (store.me.zerg_mine.list), and the player's own part (.me).
local function on_zrg(id, leader, kind, body)
    local z = store.me.zerg_mine;
    if kind == 'H' or z == nil or z.id ~= id then
        z = { id = id, leader = cap(leader), list = {}, t = os.time() };
        store.me.zerg_mine = z;
        if kind == 'H' then store.save(); return; end
    end
    local role, n = kind:match('^([BC])(%d)$');
    if role == nil then return; end
    local name, what, ends = body:match('^%s*(%a+) %a+ (.-); P1>P2>P3; then (%a+)');
    if name == nil then return; end
    local a, b = what:match('^(.-) %+ (.*)$');
    local e = { role = (role == 'B') and 'BRD' or 'COR', n = tonumber(n), name = cap(name), a = a or what, b = b or '', stay = ends == 'stays' };
    for i = #z.list, 1, -1 do
        if z.list[i].role == e.role and z.list[i].n == e.n then table.remove(z.list, i); end
    end
    z.list[#z.list + 1] = e;
    if e.name == raid.my_name() then
        z.me = e;
        say(('Zerg: you are %s %d: %s + %s, party 1 > 2 > 3, then %s.'):format(e.role, e.n, e.a, e.b,
            e.stay and 'stay in party 3' or 'leave the alliance'));
        if raid.events.on_zerg then raid.events.on_zerg(z); end
    end
    store.save();
end

--------------------------------------------------------------------------------
-- Incoming chat. Returns true when the line should be hidden.
--------------------------------------------------------------------------------
local handle_text;
local err_at = -100;

--- Incoming chat, protected: a line the addon cannot handle (from a newer or older copy, or just
--- garbled) is skipped, never stops the addon. Returns true when the line should be hidden.
function raid.on_text(message)
    local ok, res = pcall(handle_text, message);
    if ok then
        -- debug: the line is still read, just never hidden
        if res and store.me and store.me.cfg.debug_chat == true then return false; end
        return res;
    end
    if os.clock() - err_at > 30 then   -- say so at most every 30 s
        err_at = os.clock();
        warn('Skipped a chat line it could not read (a different addon version?): ' .. tostring(res):sub(1, 120));
    end
    return false;
end

handle_text = function (message)
    if store.me == nil then return false; end
    local line = tostring(message or ''):gsub('\253[^\253]*\253', ''):gsub('[\30\31\127].', '');
    local hide = store.me.cfg.hide_proto;

    -- the game refused a line (sent too soon after another): send it again
    if line:find('A command error occurred', 1, true) then resend_refused(); return false; end
    if line:find('Your tell was not received', 1, true) then return tell_missed() == true; end

    -- the bot: "Name>> !rr ..." (an incoming tell)
    local sender, rest = line:match('(%a+)>>%s*(![Rr][Rr].*)$');
    if sender then
        bot(cap(sender), '!rr' .. rest:sub(4));
        return hide and raid.get() ~= nil;
    end
    -- the bot in party chat too: "(Name) !rr help" / "(Name) !rr WHM/SCH" (answered by tell, not in chat)
    sender, rest = line:match('^%s*%((%a+)%)%s*(![Rr][Rr].*)$');
    if sender and cap(sender) ~= raid.my_name() then
        bot(cap(sender), '!rr' .. rest:sub(4));
        return false;
    end
    if line:find('[RR] ', 1, true) then
        return hide and line:find('^%s*>>') ~= nil;   -- our own bot replies, echoed back
    end

    local s, e, kind, fields = line:find('%[RR:(%u+):([^%]]*)%]');
    if not s then return false; end
    local body = line:sub(e + 1);
    local f = {};
    for v in (fields .. ':'):gmatch('([^:]*):') do f[#f + 1] = v; end

    -- our own tracked tell, echoed: ">>Name : [RR:POLL..." / "[RR:YOU..." (reported when the batch is done)
    local echo_to = line:match('>>%s*(%a+)%s*:');
    if echo_to and batch and batch.kinds[kind] and batch.set[cap(echo_to)] then return true; end

    if kind == 'POLL' then
        on_poll(f[1], f[2], f[3], line:find('>>', 1, true) ~= nil);
    elseif kind == 'POST' then
        on_post(f[1], f[2], f[3]);
    elseif kind == 'ASG' then
        local pn, plus = (f[2] or ''):match('^(%d)(%+?)$');
        if pn then on_asg(f[1], tonumber(pn), plus == '+', body); end
    elseif kind == 'YOU' then
        local lead = line:match('(%a+)>>');
        if lead then on_you(f[1], lead, tonumber(f[2]), f[3], f[4] or '', body); end
    elseif kind == 'ZRG' then
        on_zrg(f[1], f[2], f[3] or '', body);
    elseif kind == 'UNA' then
        on_una(f[1], f[2] == '+', body);
    elseif kind == 'SBY' then
        on_sby(f[1], f[2] == '+', body);
    elseif kind == 'STB' then
        local lead = line:match('(%a+)>>');
        if lead then on_stb(f[1], lead, f[2], f[3] or '', f[4] or '', body); end
    elseif kind == 'REG' then
        -- from a tell ("Name>> ...") or party chat ("(Name) ..."), and only for the sender themself
        local from = line:match('(%a+)>>') or line:match('%((%a+)%)');
        if from and cap(from) == cap(f[2]) then on_reg(f[1], f[2], f[3], body, ver_of(f[4]), f[5]); end
        return hide;
    elseif kind == 'ACK' then
        if line:match('(%a+)>>') then on_ack(f[1], f[2], ver_of(f[3])); end
        return hide;
    elseif kind == 'GOT' then
        local from = line:match('(%a+)>>');
        if from then on_got(from, f[2], f[3], f[4]); end
        return hide;
    elseif kind == 'OUT' then
        local from = line:match('(%a+)>>');
        if from then on_out(from, f[1], body); end
        return hide;
    elseif kind == 'END' then
        if echo_to then return hide; end   -- our own, going out
        local from = line:match('(%a+)>>');
        if from then on_end(from, f[1], body); end
        return hide;
    elseif kind == 'LDR' then
        local from = line:match('(%a+)>>');
        if from then on_ldr(from, f[1], f[2], f[3] or '', body); end
        return hide;
    end
    return false;
end

--------------------------------------------------------------------------------
-- Once a second: noticing an alliance being joined
--------------------------------------------------------------------------------
local was_ally = nil;
local ally_seen = 0;   -- os.time() you were last seen in an alliance
local JOIN_GAP = 120;  -- out of any alliance this long (seconds) before being in one counts as joining:
                       -- while you zone, the other parties drop out for a moment and come back
function raid.watch()
    if store.me == nil then return; end
    local now = raid.in_alliance();
    if was_ally == false and now and store.me.cfg.check_join and raid.pending == nil
        and os.time() - ally_seen >= JOIN_GAP then
        -- jobs already sent, or an assignment, in the last 3 hours: this raid has them, no need to ask
        local m = raid.mine();
        local last = rawget(store.me, 'last_reply');
        local recent = (type(last) == 'table' and os.time() - (tonumber(rawget(last, 't')) or 0) < 3 * 3600)
            or (m ~= nil and os.time() - (tonumber(rawget(m, 't')) or 0) < 3 * 3600);
        if not recent then
            raid.pending = { join = true, id = m and m.id, leader = m and m.leader, fight = m and m.fight };
            if raid.events.on_poll then raid.events.on_poll(raid.pending); end
        end
    end
    if now then ally_seen = os.time(); end
    was_ally = now;
end

return raid;
