--[[
  search.lua - a quiet look-up on the game's search server (what /sea shows), for Raid Roles.

  Tells whether a player is online and in a party, with no chat line and no /sea window: the party
  leader's invites use it to ask players in another party to leave it first. One look-up at a time,
  non-blocking (M.poll runs every frame), results kept a minute.

  Written for Raid Roles from the protocol (TCP, client speaks first):
    request  = u16 length, 6 zero bytes, Blowfish body (ECB, 8-byte blocks), 4-byte random seed
    body     = 3 zeros, type 3 (search), 4 zeros, size byte, bit-packed name filter, then MD5 of the rest
    key      = MD5(base key .. seed); the reply's key adds the 4 body bytes before the MD5
    Blowfish = the server's variant: F(x) = S0[a] + S2[c] + 32 + (S1[b] & 1) + 32 + (S3[d] & 1)
               (each low bit XOR 32), key bytes taken as signed, blocks as little-endian words.
    bits     = most significant first in each byte; a value's top bit first.
    entry    = size byte, then fields: 5-bit type and its value (name: 4-bit length, 7-bit letters).
    flags1   = 0x2000 in a party; 0x0008 party leader (checked in game: leader 0x2008, member 0x2000).
]]

local bit = require('bit');
local band, bor, bxor, bnot = bit.band, bit.bor, bit.bxor, bit.bnot;
local lshift, rshift, rol, tobit = bit.lshift, bit.rshift, bit.rol, bit.tobit;
local unpack = table.unpack or unpack;

local have_socket, socket = pcall(require, 'socket');

local M = {
    host    = '100.4.171.10',   -- the server's search address
    port    = 54002,
    timeout = 5,                -- seconds for one look-up
    keep    = 60,               -- seconds a result is trusted
};

local KEY = string.char(0x30, 0x73, 0x3D, 0x6D, 0x3C, 0x31, 0x49, 0x5A, 0x32, 0x7A, 0x42, 0x43, 0x63, 0x38, 0x7B, 0x7E);

local IN_PARTY, LEADER = 0x2000, 0x0008;

----------------------------------------------------------------------------------------------------
-- MD5 (RFC 1321)
----------------------------------------------------------------------------------------------------
local MD5_K, MD5_R = {}, {};
for i = 1, 64 do MD5_K[i] = tobit(math.floor(math.abs(math.sin(i)) * 4294967296)); end
do
    local turns = { { 7, 12, 17, 22 }, { 5, 9, 14, 20 }, { 4, 11, 16, 23 }, { 6, 10, 15, 21 } };
    for i = 0, 63 do MD5_R[i + 1] = turns[math.floor(i / 16) + 1][i % 4 + 1]; end
end

local function le32(v)
    return string.char(band(v, 255), band(rshift(v, 8), 255), band(rshift(v, 16), 255), band(rshift(v, 24), 255));
end

local function word_at(s, p)
    local a, b, c, d = s:byte(p, p + 3);
    return bor(a, lshift(b, 8), lshift(c, 16), lshift(d, 24));
end

local function md5(s)
    local n = #s;
    s = s .. '\128' .. string.rep('\0', (55 - n) % 64) .. le32(n * 8) .. le32(math.floor(n * 8 / 4294967296));
    local h0, h1, h2, h3 = tobit(0x67452301), tobit(0xEFCDAB89), tobit(0x98BADCFE), tobit(0x10325476);
    local X = {};
    for at = 1, #s, 64 do
        for w = 0, 15 do X[w] = word_at(s, at + w * 4); end
        local a, b, c, d = h0, h1, h2, h3;
        for i = 0, 63 do
            local f, g;
            if i < 16 then
                f, g = bor(band(b, c), band(bnot(b), d)), i;
            elseif i < 32 then
                f, g = bor(band(d, b), band(bnot(d), c)), (5 * i + 1) % 16;
            elseif i < 48 then
                f, g = bxor(b, c, d), (3 * i + 5) % 16;
            else
                f, g = bxor(c, bor(b, bnot(d))), (7 * i) % 16;
            end
            f = tobit(f + a + MD5_K[i + 1] + X[g]);
            a, d, c = d, c, b;
            b = tobit(b + rol(f, MD5_R[i + 1]));
        end
        h0, h1, h2, h3 = tobit(h0 + a), tobit(h1 + b), tobit(h2 + c), tobit(h3 + d);
    end
    return le32(h0) .. le32(h1) .. le32(h2) .. le32(h3);
end

----------------------------------------------------------------------------------------------------
-- Blowfish, the server's variant. Returns encrypt(L, R) and decrypt(L, R).
----------------------------------------------------------------------------------------------------
local function blowfish(key)
    local pi = require('bfpi');   -- the fractional hex digits of pi: P[18], then S1..S4
    local P, S0, S1, S2, S3 = {}, {}, {}, {}, {};
    for i = 0, 17 do P[i] = tobit(pi[i + 1]); end
    for i = 0, 255 do
        S0[i] = tobit(pi[19 + i]);
        S1[i] = tobit(pi[19 + 256 + i]);
        S2[i] = tobit(pi[19 + 512 + i]);
        S3[i] = tobit(pi[19 + 768 + i]);
    end
    local function F(x)
        return tobit(bxor(band(S1[band(rshift(x, 8), 255)], 1), 32) + bxor(band(S3[rshift(x, 24)], 1), 32)
            + S2[band(rshift(x, 16), 255)] + S0[band(x, 255)]);
    end
    local function enc(l, r)
        for i = 0, 15 do
            l = bxor(l, P[i]);
            r = bxor(r, F(l));
            l, r = r, l;
        end
        return bxor(r, P[17]), bxor(l, P[16]);
    end
    local function dec(l, r)
        for i = 17, 2, -1 do
            l = bxor(l, P[i]);
            r = bxor(r, F(l));
            l, r = r, l;
        end
        return bxor(r, P[0]), bxor(l, P[1]);
    end
    local j, n = 1, #key;
    for i = 0, 17 do
        local d = 0;
        for _ = 1, 4 do
            local b = key:byte(j);
            if b >= 128 then b = bor(b, 0xFFFFFF00); end   -- the server reads key bytes as signed
            d = bor(lshift(d, 8), b);
            j = j % n + 1;
        end
        P[i] = bxor(P[i], d);
    end
    local l, r = 0, 0;
    for i = 0, 17, 2 do
        l, r = enc(l, r);
        P[i], P[i + 1] = l, r;
    end
    for _, box in ipairs({ S0, S1, S2, S3 }) do
        for i = 0, 255, 2 do
            l, r = enc(l, r);
            box[i], box[i + 1] = l, r;
        end
    end
    return enc, dec;
end

--- Runs a cipher over a string of 8-byte blocks (little-endian words).
local function ecb(fn, s)
    local out = {};
    for at = 1, #s, 8 do
        local l, r = fn(word_at(s, at), word_at(s, at + 4));
        out[#out + 1] = le32(l) .. le32(r);
    end
    return table.concat(out);
end

----------------------------------------------------------------------------------------------------
-- Bits: offset 0 is the top bit of the first byte.
----------------------------------------------------------------------------------------------------
local function put_bits(buf, o, v, n)
    for i = n - 1, 0, -1 do
        if band(rshift(v, i), 1) == 1 then
            local k = math.floor(o / 8) + 1;
            buf[k] = bor(buf[k], lshift(1, 7 - o % 8));
        end
        o = o + 1;
    end
    return o;
end

local function get_bits(s, o, n)
    local v = 0;
    for _ = 1, n do
        local b = s:byte(math.floor(o / 8) + 1) or 0;
        v = v * 2 + band(rshift(b, 7 - o % 8), 1);
        o = o + 1;
    end
    return v, o;
end

----------------------------------------------------------------------------------------------------
-- Request and reply
----------------------------------------------------------------------------------------------------
--- The search packet for one name, with its seed and the 4 bytes the reply key needs.
local function request(name)
    local n = math.min(#name, 15);
    local size = math.ceil((5 + 1 + 1 + 5 + 7 * n) / 8);   -- type, sort, present, length, letters
    local len = math.ceil((9 + size + 16) / 8) * 8;
    local packed = {};
    for i = 1, size do packed[i] = 0; end
    local o = put_bits(packed, 0, 0, 5);   -- field: name
    o = put_bits(packed, o, 0, 1);         -- sort
    o = put_bits(packed, o, 1, 1);         -- present
    o = put_bits(packed, o, n, 5);
    for i = 1, n do o = put_bits(packed, o, band(name:byte(i), 127), 7); end
    local body = { 0, 0, 0, 3, 0, 0, 0, 0, size };
    for i = 1, size do body[9 + i] = packed[i]; end
    for i = 10 + size, len - 16 do body[i] = 0; end
    local head = string.char(unpack(body, 1, len - 16));
    head = head .. md5(head);
    local seed = string.char(math.random(0, 255), math.random(0, 255), math.random(0, 255), math.random(0, 255));
    local tail = head:sub(len - 19, len - 16);
    local enc = blowfish(md5(KEY .. seed));
    local total = 12 + len;
    return string.char(total % 256, math.floor(total / 256), 0, 0, 0, 0, 0, 0) .. ecb(enc, head) .. seed, seed, tail;
end

-- value bits of each field type in a reply entry (type 0, the name, is read on its own)
local FIELD_BITS = {
    [0x01] = 10, [0x02] = 2, [0x03] = 10, [0x04] = 16, [0x05] = 4, [0x06] = 16,
    [0x08] = 20, [0x0E] = 32, [0x10] = 8, [0x11] = 32, [0x16] = 32, [0x17] = 16,
};

--- The players in a reply: { { name, flags } }, and how many the server matched.
local function read_reply(data, seed, tail)
    local _, dec = blowfish(md5(KEY .. seed .. tail));
    local b = ecb(dec, data:sub(9, 8 + math.floor((#data - 12) / 8) * 8));
    if #b < 16 then return {}, 0; end
    local total = b:byte(7) + b:byte(8) * 256;
    local last = math.min(#b, b:byte(1) + b:byte(2) * 256 - 8);
    local list, at = {}, 16;   -- byte offset of the first entry's size byte
    while at < last do
        local size = b:byte(at + 1);
        if size == nil or size == 0 then break; end
        local o, stop = (at + 1) * 8, (at + 1 + size) * 8;
        local e, t = { flags = 0 }, nil;
        t, o = get_bits(b, o, 5);
        if t == 0 then
            local n, letters = 0, {};
            n, o = get_bits(b, o, 4);
            for k = 1, n do letters[k], o = get_bits(b, o, 7); end
            e.name = string.char(unpack(letters));
            while o + 5 <= stop do
                t, o = get_bits(b, o, 5);
                local w = FIELD_BITS[t];
                if w == nil or o + w > stop then break; end
                local v;
                v, o = get_bits(b, o, w);
                if t == 0x06 then e.flags = v; end
            end
            list[#list + 1] = e;
        end
        at = at + 1 + size;
    end
    return list, total;
end

----------------------------------------------------------------------------------------------------
-- Look-ups: a queue, one connection at a time, polled every frame.
-- A result: { state = 'online' | 'offline' | 'unknown', party, leader, flags, why, t }
----------------------------------------------------------------------------------------------------
local cache, queue, queued, cur, waiters = {}, {}, {}, nil, {};

local function key_of(name) return tostring(name or ''):lower(); end

local function fresh(name, age)
    local r = cache[key_of(name)];
    return r ~= nil and (os.clock() - r.t) < (age or M.keep);
end

local function run_waiters()
    for i = #waiters, 1, -1 do
        local w = waiters[i];
        local done = true;
        for _, n in ipairs(w.names) do
            local r = cache[key_of(n)];
            if r == nil or (w.need[key_of(n)] and r.t < w.t0) then done = false; break; end
        end
        if done then
            table.remove(waiters, i);
            local out = {};
            for _, n in ipairs(w.names) do out[n] = cache[key_of(n)]; end
            pcall(w.cb, out);
        end
    end
end

local function finish(res)
    res.t = os.clock();
    cache[cur.key] = res;
    if cur.sock then pcall(cur.sock.close, cur.sock); end
    cur = nil;
    run_waiters();
end

local function verdict(name, list, total)
    local want = key_of(name);
    for _, e in ipairs(list) do
        if key_of(e.name) == want then
            return { state = 'online', flags = e.flags, party = band(e.flags, IN_PARTY) ~= 0, leader = band(e.flags, LEADER) ~= 0 };
        end
    end
    -- more matches than the server sent back: absence proves nothing
    if total > #list then return { state = 'unknown', why = 'too many matches' }; end
    return { state = 'offline' };
end

local function begin(name)
    queued[key_of(name)] = nil;
    cur = { name = name, key = key_of(name), buf = '', sent = 0, deadline = os.clock() + M.timeout };
    if not have_socket then finish({ state = 'unknown', why = 'no socket library' }); return; end
    local ok, pkt, seed, tail = pcall(request, name);
    if not ok then finish({ state = 'unknown', why = tostring(pkt) }); return; end
    cur.pkt, cur.seed, cur.tail = pkt, seed, tail;
    local s = socket.tcp();
    if s == nil then finish({ state = 'unknown', why = 'no socket' }); return; end
    cur.sock = s;
    s:settimeout(0);
    local c, err = s:connect(M.host, M.port);
    if c == nil and err ~= 'timeout' then finish({ state = 'unknown', why = tostring(err) }); return; end
    cur.state = 'connect';
end

local function step()
    local s = cur.sock;
    if cur.state == 'connect' then
        local _, w = socket.select(nil, { s }, 0);
        if w == nil or w[1] == nil then return; end
        cur.state = 'send';
    end
    if cur.state == 'send' then
        local last, err, part = s:send(cur.pkt, cur.sent + 1);
        last = last or part;
        if last then cur.sent = last; end
        if err and err ~= 'timeout' then finish({ state = 'unknown', why = tostring(err) }); return; end
        if cur.sent < #cur.pkt then return; end
        cur.state = 'recv';
    end
    if cur.state == 'recv' then
        while true do
            local need = (cur.need or 2) - #cur.buf;
            if need <= 0 then
                if cur.need then break; end
                cur.need = cur.buf:byte(1) + cur.buf:byte(2) * 256;
                if cur.need < 20 or cur.need > 16384 then finish({ state = 'unknown', why = 'bad reply' }); return; end
            else
                local d, err, part = s:receive(need);
                d = d or part or '';
                cur.buf = cur.buf .. d;
                if #d == 0 then
                    if err ~= nil and err ~= 'timeout' then finish({ state = 'unknown', why = tostring(err) }); end
                    return;
                end
            end
        end
        local ok, list, total = pcall(read_reply, cur.buf, cur.seed, cur.tail);
        if not ok then finish({ state = 'unknown', why = tostring(list) }); return; end
        finish(verdict(cur.name, list, total));
    end
end

--- Every frame: starts the next look-up or moves the current one along (never waits).
function M.poll()
    if cur == nil then
        if #queue == 0 then return; end
        begin(table.remove(queue, 1));
        return;
    end
    if os.clock() > cur.deadline then finish({ state = 'unknown', why = 'no answer' }); return; end
    local ok, err = pcall(step);
    if not ok and cur then finish({ state = 'unknown', why = tostring(err) }); end
end

--- Looks these names up (those without a result newer than max_age seconds). cb(results by name) runs
--- once all of them have one; right away if they all do already.
function M.check(names, cb, max_age)
    local t0 = os.clock();
    local need = false;
    for _, n in ipairs(names) do
        if not fresh(n, max_age) then
            need = true;
            local k = key_of(n);
            if not queued[k] and not (cur and cur.key == k) then
                queued[k] = true;
                queue[#queue + 1] = n;
            end
        end
    end
    if cb == nil then return; end
    if not need then
        local out = {};
        for _, n in ipairs(names) do out[n] = cache[key_of(n)]; end
        cb(out);
        return;
    end
    -- a name looked up for this call needs a result newer than the call; the others have theirs
    local w = { names = names, cb = cb, t0 = t0, need = {} };
    for _, n in ipairs(names) do
        if not fresh(n, max_age) then w.need[key_of(n)] = true; end
    end
    waiters[#waiters + 1] = w;
end

--- The last result for a name (or nil), and whether a look-up for it is waiting or running.
function M.result(name)
    local k = key_of(name);
    return cache[k], (queued[k] == true) or (cur ~= nil and cur.key == k);
end

M.available = have_socket;

return M;
