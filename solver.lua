--[[
raidroles - auto assignment.

Fills the composition's open slots from the registered members with the Hungarian algorithm
(minimum cost matching): the most slots filled first, then each member on the job they ranked
highest. Locked slots are kept as they are and their members take no other slot.
--]]

local data = require('data');

local solver = {};

local INF_PAIR = 1000000;   -- member can't play the slot
local LEAVE    = 1000;      -- a slot left open / a member left on the bench (each side)
local NO_SUB   = 60;        -- the slot names a subjob the member did not list for that job
local SPLIT    = 500;       -- a linked character (main / alt) in another party than the rest of its group:
                            -- worse than any job preference, but better than leaving a slot open

--[[
What it costs to put member m in a slot asking for req, and the job they would play. Lower is better:
  gear on that job      BIS 0, GOOD (or unrated) 10, TEMU 20
  their preference      2 per place down their list
  a role, not a job     1 (a slot asking for exactly this job is the better fit)
  missing subjob        60 (still possible, but only when nobody better fits)
--]]
function solver.cost(req, m)
    local main, want = data.split_req(req);
    local best, best_job = nil, nil;
    for rank, j in ipairs(m.jobs or {}) do
        if data.job_fits(req, j) then
            local c = data.gear_cost(data.gear_of(m, j)) * 10 + (rank - 1) * 2 + (data.JOB_ID[main] and 0 or 1);
            if want ~= '' and not data.has_sub(m, j, want) then c = c + NO_SUB; end
            if best == nil or c < best then best, best_job = c, j; end
        end
    end
    return best, best_job;
end

-- Hungarian algorithm on a square cost matrix a[1..n][1..n]. Returns match[row] = col.
local function hungarian(a, n)
    local INF = math.huge;
    local u, v, p, way = {}, {}, {}, {};
    for i = 0, n do u[i] = 0; v[i] = 0; p[i] = 0; way[i] = 0; end
    for i = 1, n do
        p[0] = i;
        local j0 = 0;
        local minv, used = {}, {};
        for j = 0, n do minv[j] = INF; used[j] = false; end
        repeat
            used[j0] = true;
            local i0, delta, j1 = p[j0], INF, 0;
            for j = 1, n do
                if not used[j] then
                    local cur = a[i0][j] - u[i0] - v[j];
                    if cur < minv[j] then minv[j] = cur; way[j] = j0; end
                    if minv[j] < delta then delta = minv[j]; j1 = j; end
                end
            end
            for j = 0, n do
                if used[j] then u[p[j]] = u[p[j]] + delta; v[j] = v[j] - delta;
                else minv[j] = minv[j] - delta; end
            end
            j0 = j1;
        until p[j0] == 0;
        repeat
            local j1 = way[j0];
            p[j0] = p[j1];
            j0 = j1;
        until j0 == 0;
    end
    local match = {};
    for j = 1, n do if p[j] ~= 0 then match[p[j]] = j; end end
    return match;
end

--[[
comp:    { { label, slots = { req x6 } }, ... }
assign:  { { { name, job, lock }, x6 }, ... }  (current grid; locked cells are kept)
roster:  { [name] = { jobs = { 'WHM', ... }, ... } }
Returns a new assign grid and the list of members left on the bench.
--]]
function solver.solve(comp, assign, roster)
    local out = {};
    local taken = {};
    local slots = {};
    for p, party in ipairs(comp) do
        out[p] = {};
        for s = 1, #party.slots do
            local req = party.slots[s] or '';
            local cur = assign[p] and assign[p][s] or nil;
            if cur and cur.lock and cur.name ~= '' then
                out[p][s] = { name = cur.name, job = cur.job, sub = cur.sub or '', lock = true };
                taken[cur.name] = true;
            else
                out[p][s] = { name = '', job = '', sub = '', lock = false };
                if req ~= '' then slots[#slots + 1] = { p = p, s = s, req = req }; end
            end
        end
    end

    local members = {};
    for name, r in pairs(roster) do
        if not taken[name] and r.jobs and #r.jobs > 0 and not r.out then members[#members + 1] = name; end
    end
    table.sort(members);

    local n = math.max(#members, #slots);
    if n > 0 and #slots > 0 then
        local a = {};
        for i = 1, n do
            a[i] = {};
            for j = 1, n do
                local cost;
                if i > #members or j > #slots then
                    cost = LEAVE;
                else
                    cost = solver.cost(slots[j].req, roster[members[i]]) or INF_PAIR;
                end
                a[i][j] = cost;
            end
        end
        local match = hungarian(a, n);
        for i = 1, #members do
            local j = match[i];
            if j and j <= #slots and a[i][j] < INF_PAIR then
                local sl = slots[j];
                local m = roster[members[i]];
                local _, job = solver.cost(sl.req, m);
                local _, want = data.split_req(sl.req);
                out[sl.p][sl.s] = { name = members[i], job = job, sub = data.pick_sub(m, job, want), lock = false };
                taken[members[i]] = true;
            end
        end
    end

    out = solver.group_up(out, comp, roster, members, solver.groups(roster));
    taken = {};
    for _, party in ipairs(out) do for _, c in ipairs(party) do if c.name ~= '' then taken[c.name] = true; end end end

    local bench = {};
    for name, r in pairs(roster) do if not taken[name] and not r.out then bench[#bench + 1] = name; end end
    table.sort(bench);
    return out, bench;
end

--------------------------------------------------------------------------------
-- Linked characters: one player's main and alt(s) want the same party.
--------------------------------------------------------------------------------

--- The groups of linked characters in a roster (members whose .pair names another member): { { names } }.
function solver.groups(roster)
    local parent = {};
    local function find(x)
        while parent[x] ~= x do x = parent[x]; end
        return x;
    end
    for name, m in pairs(roster) do
        local other = type(m) == 'table' and rawget(m, 'pair') or nil;
        if type(other) == 'string' and other ~= '' and other ~= name and rawget(roster, other) ~= nil then
            parent[name] = parent[name] or name;
            parent[other] = parent[other] or other;
            local a, b = find(name), find(other);
            if a ~= b then parent[a] = b; end
        end
    end
    local by = {};
    for name in pairs(parent) do
        local root = find(name);
        by[root] = by[root] or {};
        table.insert(by[root], name);
    end
    local out = {};
    for _, g in pairs(by) do
        if #g >= 2 then table.sort(g); out[#out + 1] = g; end
    end
    table.sort(out, function (a, b) return a[1] < b[1]; end);
    return out;
end

--- Every ordered pick of k different items from list: fn(pick) (pick is reused: copy what you keep).
local function picks(list, k, fn)
    local used, pick = {}, {};
    local function step(d)
        if d > k then fn(pick); return; end
        for i = 1, #list do
            if not used[i] then
                used[i] = true;
                pick[d] = list[i];
                step(d + 1);
                used[i] = false;
            end
        end
    end
    step(1);
end

local function cell_for(comp, p, s, name, roster)
    local req = comp[p].slots[s] or '';
    local m = roster[name];
    local _, job = solver.cost(req, m);
    local _, want = data.split_req(req);
    return { name = name, job = job, sub = data.pick_sub(m, job, want), lock = false };
end

local function copy_grid(g)
    local out = {};
    for p, party in ipairs(g) do
        out[p] = {};
        for s, c in ipairs(party) do out[p][s] = c; end
    end
    return out;
end

--- What a whole grid costs: each filled slot's cost, each open slot and benched member LEAVE, and SPLIT
--- for each linked character away from the biggest part of its group.
local function score(g, comp, roster, members, groups)
    local total, at = 0, {};
    for p, party in ipairs(comp) do
        for s = 1, #party.slots do
            local req, c = party.slots[s] or '', g[p][s];
            if c.name ~= '' then
                at[c.name] = p;
                if not c.lock and req ~= '' then total = total + (solver.cost(req, roster[c.name]) or INF_PAIR); end
            elseif req ~= '' then
                total = total + LEAVE;
            end
        end
    end
    for _, n in ipairs(members) do if at[n] == nil then total = total + LEAVE; end end
    for _, grp in ipairs(groups) do
        local count, placed, most = {}, 0, 0;
        for _, n in ipairs(grp) do
            local p = at[n];
            if p then
                placed = placed + 1;
                count[p] = (count[p] or 0) + 1;
                if count[p] > most then most = count[p]; end
            end
        end
        total = total + SPLIT * (placed - most);
    end
    return total;
end

--[[
Moves linked characters into one party when the fill split them. For each group and each party it
tries every way to move the group's other members into that party's slots they can play; whoever
they push out takes one of the slots they left (if they can play it) or goes to the bench. The
cheapest grid wins, so job preferences still decide who plays what. Locked members stay put.
--]]
function solver.group_up(out, comp, roster, members, groups)
    if #groups == 0 or #comp < 2 then return out; end
    local best = score(out, comp, roster, members, groups);
    for _ = 1, 3 do
        local better = false;
        for _, grp in ipairs(groups) do
            local in_grp, where = {}, {};
            for _, n in ipairs(grp) do in_grp[n] = true; end
            for p, party in ipairs(out) do
                for s, c in ipairs(party) do if c.name ~= '' then where[c.name] = { p, s }; end end
            end
            local keep = nil;
            for p = 1, #comp do
                local ok, movers = true, {};
                for _, n in ipairs(grp) do
                    local w = where[n];
                    if w and w[1] ~= p then
                        if out[w[1]][w[2]].lock then ok = false; break; end
                        movers[#movers + 1] = n;
                    end
                end
                local open = {};
                if ok and #movers > 0 and #movers <= 3 then
                    for s = 1, #comp[p].slots do
                        local c = out[p][s];
                        if not c.lock and (comp[p].slots[s] or '') ~= '' and not in_grp[c.name] then open[#open + 1] = s; end
                    end
                end
                if ok and #movers > 0 and #movers <= 3 and #open >= #movers then
                    picks(open, #movers, function (to)
                        for i, n in ipairs(movers) do
                            if solver.cost(comp[p].slots[to[i]], roster[n]) == nil then return; end
                        end
                        local g = copy_grid(out);
                        local freed, pushed = {}, {};
                        for i, n in ipairs(movers) do
                            local w = where[n];
                            g[w[1]][w[2]] = { name = '', job = '', sub = '', lock = false };
                            freed[#freed + 1] = w;
                            local occ = out[p][to[i]].name;
                            if occ ~= '' then pushed[#pushed + 1] = occ; end
                            g[p][to[i]] = cell_for(comp, p, to[i], n, roster);
                        end
                        -- the pushed-out members: a freed slot each, or the bench (false)
                        local spots = {};
                        for _, f in ipairs(freed) do spots[#spots + 1] = f; end
                        for _ = 1, #pushed do spots[#spots + 1] = false; end
                        picks(spots, #pushed, function (dest)
                            local g2 = (#pushed > 0) and copy_grid(g) or g;
                            for i, n in ipairs(pushed) do
                                local f = dest[i];
                                if f then
                                    if solver.cost(comp[f[1]].slots[f[2]] or '', roster[n]) == nil then return; end
                                    g2[f[1]][f[2]] = cell_for(comp, f[1], f[2], n, roster);
                                end
                            end
                            local sc = score(g2, comp, roster, members, groups);
                            if sc < best then best, keep = sc, g2; end
                        end);
                    end);
                end
            end
            if keep then out = keep; better = true; end
        end
        if not better then break; end
    end
    return out;
end

return solver;
