--[[
raidroles - the windows, in Vanacore's style (vcmenu).

    main window    My Jobs, My Assignment | Leader: Raid Board, Roll Call, Fights, Zerg,
                   Pop Rolls, Pop History (pops_ui.lua) | Settings, Help
    raid check     a small window asking the member to send (or fix) their jobs
    assignment     a small window showing the member's party and job
--]]

require('common');
local imgui = require('imgui');
local vc    = require('vcmenu');
local data  = require('data');
local store = require('store');
local raid  = require('raid');
local solver = require('solver');
local pui    = require('pops_ui');

local C = vc.colors;
local ui = {};

local win  = vc.new_state('jobs');
local pwin = vc.new_state('main');   -- raid check prompt
local send_to, send_for = { '' }, nil;   -- the prompt's "Send to" name, and the check it was filled in for
local manual = nil;                      -- the prompt opened by hand (/roles confirm): { manual, leader, id }; a real check comes first
local watching = false;                  -- the prompt shows the send's progress until the leader confirms it
local send_status_line;                  -- (defined with the prompt; My Jobs uses it too)
local awin = vc.new_state('main');   -- assignment banner
ui.win = win;

local sel_fight = 1;                 -- the fight picked on the Fights page
local sel_roll  = nil;               -- the member picked on Roll Call
local roll_pair, roll_pair_for = { '' }, nil;   -- Roll Call: the picked member's main / alt box
local buf_fight_name = { '' };
local buf_add_name, buf_add_jobs = { '' }, { '' };
local buf_notes = { '' };

local function z(n) return vc.z(n); end

local function save_scale(s)
    store.me.cfg.ui_scale = s;
    win.scale, pwin.scale, awin.scale = s, s, s;
    store.save();
end

local function input(id, buf, w, hint)
    pcall(imgui.PushItemWidth, w and z(w) or -1);
    local ok, edited;
    if hint then ok, edited = pcall(imgui.InputTextWithHint, id, hint, buf, 64); end
    if not ok then ok, edited = pcall(imgui.InputText, id, buf, 64); end
    pcall(imgui.PopItemWidth);
    return ok and edited;
end

local function tip(t) if imgui.IsItemHovered() then imgui.SetTooltip(t); end end

local function big(text, col, px)
    if vc.has_fonts() then
        vc.in_font('bi', px or 30, function() imgui.TextColored(col or C.text, text); end);
    else
        pcall(imgui.SetWindowFontScale, 1.8 * vc.scale());
        imgui.TextColored(col or C.text, text);
        pcall(imgui.SetWindowFontScale, vc.scale());
    end
end

local function chip(text, col)
    imgui.PushStyleColor(ImGuiCol_Button, col or C.seg);
    imgui.PushStyleColor(ImGuiCol_ButtonHovered, col or C.seg);
    imgui.PushStyleColor(ImGuiCol_ButtonActive, col or C.seg);
    imgui.Button(text);
    imgui.PopStyleColor(3);
end

local function jobs_line(jobs)
    if jobs == nil or #jobs == 0 then return '-'; end
    return table.concat(jobs, ' ');
end

--- A fixed-height framed scrolling panel (vcmenu's list look), for lists that should not fill the page.
local function fixed_list(id, h, fn, always_scroll)
    imgui.PushStyleColor(ImGuiCol_ChildBg, C.side);
    imgui.PushStyleColor(ImGuiCol_Border, C.line);
    imgui.PushStyleColor(ImGuiCol_ScrollbarBg, always_scroll and C.field or { 0, 0, 0, 0 });
    imgui.PushStyleVar(ImGuiStyleVar_ChildRounding, z(6));
    imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, { z(4), z(4) });
    imgui.PushStyleVar(ImGuiStyleVar_ItemSpacing, { 0, 0 });
    local flags = always_scroll and (ImGuiWindowFlags_AlwaysVerticalScrollbar or 16384) or 0;
    if imgui.BeginChild(id, { 0, z(h) }, true, flags) then
        if not vc.has_fonts() then pcall(imgui.SetWindowFontScale, vc.scale()); end
        vc.safe(fn);
    end
    imgui.EndChild();
    imgui.PopStyleVar(3);
    imgui.PopStyleColor(3);
end

--- A row of on/off buttons, framed as one group (the ones on show a +). set: { key = true };
--- toggle(key) returns false when it would leave none on.
local function chan_toggles(id, opts, set, toggle, what)
    local gx, gy = vc.screen_pos();
    for i, op in ipairs(opts) do
        if i > 1 then imgui.SameLine(0, 0); end
        local on = set[op[1]] == true;
        imgui.PushStyleColor(ImGuiCol_Button, on and C.seg or C.field);
        imgui.PushStyleColor(ImGuiCol_Text, on and C.text or C.dim);
        local clicked = imgui.Button((on and '+ ' or '') .. op[2] .. '##' .. id .. i);
        imgui.PopStyleColor(2);
        if clicked and not toggle(op[1]) then raid.warn(('Pick at least one place for the %s to go.'):format(what)); end
        tip(on and ('On: the %s goes here. Click to turn it off.'):format(what) or ('Off. Click to send the %s here too.'):format(what));
    end
    pcall(function()
        local x1, y1 = vc.xy(imgui.GetItemRectMax());
        imgui.GetWindowDrawList():AddRect({ gx - 1, gy - 1 }, { x1 + 1, y1 + 1 }, vc.u32(C.line), z(6), 0, 1);
    end);
end
local POST_OPTS = { { 'p', 'Party/Alliance' }, { 'l', 'Linkshell' }, { 'l2', 'Linkshell 2' }, { 'tells', 'Tells' } };
local CALL_OPTS = { { 'p', 'Party/Alliance' }, { 'l', 'Linkshell' }, { 'l2', 'Linkshell 2' }, { 'tells', 'Tell list' } };

--- Raid check and Post assignments first show where they go and who gets a tell: Send or Cancel.
local confirm_kind = nil;   -- 'poll' | 'post'
local function ask_send(kind)
    confirm_kind = kind;
    imgui.OpenPopup('##rr_send_ok');
end

local function wrapped(col, text)
    pcall(imgui.PushTextWrapPos, z(470));
    imgui.TextColored(col, text);
    pcall(imgui.PopTextWrapPos);
end

local function names_line(names)
    if #names <= 40 then return table.concat(names, ', '); end
    local first = {};
    for i = 1, 40 do first[i] = names[i]; end
    return table.concat(first, ', ') .. (', and %d more'):format(#names - 40);
end

local function send_confirm_popup()
    if not imgui.BeginPopup('##rr_send_ok') then return; end
    vc.safe(function()
        local gap = math.max(raid.MIN_GAP, tonumber(store.me.cfg.delay) or 2.5);
        local ok_label, go = nil, nil;
        if confirm_kind == 'poll' then
            local plan = raid.poll_plan();
            imgui.TextColored(C.text, 'Send the raid check?');
            imgui.Dummy({ 1, z(4) });
            imgui.TextColored(C.dim, 'Chat:');
            imgui.SameLine();
            wrapped(#plan.chans > 0 and C.acc or C.mute, #plan.chans > 0 and (table.concat(plan.chans, ', ') .. '  (one line each)') or 'none');
            if plan.tell_on then
                imgui.TextColored(C.dim, ('Tells, list %s:'):format(plan.list));
                imgui.SameLine();
                if #plan.tells == 0 then
                    imgui.TextColored(C.bad, 'no one checked: no tells go out');
                else
                    imgui.TextColored(C.acc, ('%d  (about %d s)'):format(#plan.tells, math.ceil(#plan.tells * gap)));
                    wrapped(C.text, names_line(plan.tells));
                end
            else
                imgui.TextColored(C.dim, 'Tells:');
                imgui.SameLine();
                imgui.TextColored(C.mute, 'none (Tell list is off)');
            end
            ok_label, go = 'Send raid check', raid.poll;
        elseif confirm_kind == 'changes' then
            local ch = raid.changes();
            if #ch == 0 then imgui.CloseCurrentPopup(); return; end
            local chans, nlines = raid.change_plan();
            imgui.TextColored(C.text, ('Post the changes? %d %s told by tell:'):format(#ch, #ch == 1 and 'person is' or 'people are'));
            imgui.Dummy({ 1, z(4) });
            local shown = 0;
            for _, c in ipairs(ch) do
                shown = shown + 1;
                if shown > 25 then imgui.TextColored(C.mute, ('  and %d more'):format(#ch - 25)); break; end
                imgui.TextColored(c.me and C.acc or C.text, '  ' .. c.name);
                imgui.SameLine(z(120));
                wrapped(C.dim, c.what .. (c.me and '  (you: your own pop-up updates, no tell)' or ''));
            end
            imgui.TextColored(C.mute, ('About %d s, plus the party leader tells of the parties that changed.'):format(math.ceil(#ch * gap)));
            if #chans > 0 and nlines > 0 then
                wrapped(C.dim, ('Chat: the parties that changed, again to %s (%d line%s each), so the board copy of every member stays right.')
                    :format(table.concat(chans, ', '), nlines, nlines == 1 and '' or 's'));
            end
            ok_label, go = 'Post changes', raid.post_changes;
        else
            local plan = raid.post_plan();
            if plan == nil then imgui.CloseCurrentPopup(); return; end
            imgui.TextColored(C.text, 'Post the assignments?');
            imgui.Dummy({ 1, z(4) });
            imgui.TextColored(C.dim, 'Chat:');
            imgui.SameLine();
            if #plan.chans > 0 then
                wrapped(C.acc, ('%s  (%d line%s each)'):format(table.concat(plan.chans, ', '), plan.lines, plan.lines == 1 and '' or 's'));
            else
                imgui.TextColored(C.mute, 'none (tells only)');
            end
            local MODE = { off = 'off', nonaddon = 'no-addon only', all = 'everyone', tells = 'everyone: Tells is on' };
            imgui.TextColored(C.dim, ('Assignment tells (%s):'):format(MODE[plan.mode] or tostring(plan.mode)));
            imgui.SameLine();
            if #plan.tells == 0 then
                imgui.TextColored(C.mute, 'none');
            else
                imgui.TextColored(C.acc, tostring(#plan.tells));
                wrapped(C.text, names_line(plan.tells));
            end
            local nlead = 0;
            if #plan.leads > 0 then
                imgui.TextColored(C.dim, 'Party leader tells:');
                for _, l in ipairs(plan.leads) do
                    wrapped(C.text, ('  %s leads %s: told to invite %d; they are told %s invites them'):format(l.name, l.title, l.n, l.name));
                    nlead = nlead + 1 + l.n;
                end
            end
            local total = #plan.tells + nlead;
            if total > 0 then
                imgui.TextColored(C.mute, ('%d tell%s in all, about %d s after the chat lines.'):format(total, total == 1 and '' or 's', math.ceil(total * gap)));
            end
            ok_label, go = 'Post assignments', raid.post;
        end
        imgui.Dummy({ 1, z(6) });
        if vc.button(ok_label .. '##sendok', 'primary') then go(); imgui.CloseCurrentPopup(); end
        imgui.SameLine();
        if vc.button('Cancel##sendno') then imgui.CloseCurrentPopup(); end
    end);
    imgui.EndPopup();
end

local function multiline(id, buf, h, size)
    local ok, edited = pcall(imgui.InputTextMultiline, id, buf, size or 1024, { -1, z(h) });
    return ok and edited;
end

--------------------------------------------------------------------------------
-- Pickers (popups)
--------------------------------------------------------------------------------
local SEL_KEEP = ImGuiSelectableFlags_DontClosePopups or 1;   -- a pick that leaves the popup open

--- The slot requirement picker: a job or role, then (optionally) a subjob. Returns the new requirement or nil.
local function req_picker(id, cur, w)
    local picked = nil;
    local main, sub = data.split_req(cur);
    local col = (cur == '' and C.mute) or ((data.ROLE[main] and not data.JOB_ID[main]) and C.teal) or C.gold;
    imgui.PushStyleColor(ImGuiCol_Text, col);
    if imgui.Button(data.req_label(cur) .. '##rq' .. id, { z(w or 84), 0 }) then imgui.OpenPopup('rqp' .. id); end
    imgui.PopStyleColor(1);
    tip('What this slot needs: a job or a role, and the subjob to bring');
    if imgui.BeginPopup('rqp' .. id) then
        local function with_sub(m) return data.norm_req(m .. (sub ~= '' and ('/' .. sub) or '')); end
        imgui.TextColored(C.teal, 'Main job');
        for i, j in ipairs(data.JOBS) do
            if (i - 1) % 6 ~= 0 then imgui.SameLine(); end
            if imgui.Selectable(j .. '##j' .. id, main == j, SEL_KEEP, { z(34), 0 }) then picked = with_sub(j); end
        end
        imgui.TextColored(C.teal, 'or a role');
        for i, r in ipairs(data.ROLES) do
            if i > 1 then imgui.SameLine(); end
            if imgui.Selectable(('%s##r%s%s'):format(r.label, r.id, id), main == r.id, SEL_KEEP, { z(58), 0 }) then picked = with_sub(r.id); end
            tip(r.jobs and table.concat(r.jobs, ' ') or 'every job');
        end
        imgui.Separator();
        imgui.TextColored(C.teal, 'Subjob');
        if main == '' then
            imgui.TextColored(C.mute, '  pick the main job first');
        else
            for i, j in ipairs(data.JOBS) do
                if (i - 1) % 6 ~= 0 then imgui.SameLine(); end
                if j ~= main and imgui.Selectable(j .. '##s' .. id, sub == j, 0, { z(34), 0 }) then picked = data.norm_req(main .. '/' .. j); end
                if j == main then imgui.Dummy({ z(34), 1 }); end
            end
            if imgui.Selectable('(their choice of subjob)##ns' .. id, sub == '') then picked = main; end
        end
        imgui.Separator();
        if imgui.Selectable('(unused slot)##u' .. id) then picked = ''; end
        imgui.EndPopup();
    end
    return picked;
end

--- The member picker for a slot. Returns a name ('' = clear) or nil.
local function member_picker(id, p, s, w, col)
    local r = raid.get();
    local cell = r.assign[p][s];
    local req = r.comp[p].slots[s];
    local _, want = data.split_req(req);
    local picked = nil;
    local label = cell.name ~= '' and cell.name or (req ~= '' and '(open)' or '');
    imgui.PushStyleColor(ImGuiCol_Text, cell.name ~= '' and (col or C.text) or C.mute);
    if imgui.Button(vc.fit_text(label, z((w or 140) - 10)) .. '##mb' .. id, { z(w or 140), 0 }) then imgui.OpenPopup('mbp' .. id); end
    imgui.PopStyleColor(1);
    if imgui.BeginPopup('mbp' .. id) then
        local fit, other = {}, {};
        for name, m in pairs(r.roster) do
            if not m.out then
                local cost, job = solver.cost(req, m);
                if job then fit[#fit + 1] = { name = name, job = job, cost = cost, m = m }; else other[#other + 1] = name; end
            end
        end
        table.sort(fit, function (a, b) if a.cost ~= b.cost then return a.cost < b.cost; end return a.name < b.name; end);
        table.sort(other);
        imgui.TextColored(C.teal, ('Can play %s  (best fit first)'):format(data.req_label(req)));
        if #fit == 0 then imgui.TextColored(C.mute, '  nobody registered'); end
        for _, f in ipairs(fit) do
            local wp = raid.slot_of(f.name);
            local where = (wp == data.SB and '  (standby)') or (wp == data.OH and '  (outside heal)') or (wp == data.OA and '  (outside add)') or (wp and ('  (in P%d)'):format(wp)) or '  (unassigned)';
            local g = data.gear_label(data.gear_of(f.m, f.job));
            local subs = data.subs_of(f.m, f.job);
            local txt = ('%s  -  %s%s%s%s'):format(f.name, f.job, g ~= '' and (' ' .. g) or '',
                #subs > 0 and ('  /' .. table.concat(subs, '/')) or '', where);
            local missing = want ~= '' and not data.has_sub(f.m, f.job, want);
            if missing then imgui.PushStyleColor(ImGuiCol_Text, C.bad); end
            if imgui.Selectable(txt .. '##f' .. id, cell.name == f.name) then picked = f.name; end
            if missing then imgui.PopStyleColor(1); tip('Did not list ' .. want .. ' as a subjob for ' .. f.job); end
        end
        if #other > 0 then
            imgui.Separator();
            imgui.TextColored(C.mute, 'Others (did not list this job)');
            for _, name in ipairs(other) do
                if imgui.Selectable(('%s  -  %s##o%s'):format(name, jobs_line(r.roster[name].jobs), id), false) then picked = name; end
            end
        end
        imgui.Separator();
        if imgui.Selectable('Clear slot##c' .. id) then picked = ''; end
        imgui.EndPopup();
    end
    return picked;
end

--------------------------------------------------------------------------------
-- Member pages
--------------------------------------------------------------------------------
local sel_job = nil;   -- the job whose subjobs are being picked on My Jobs

local function changed()
    raid.refresh_self();   -- only if you are signed up on your own board already
    store.save();
end

local function set_jobs(jobs)
    store.me.jobs = jobs;
    local keep = {};
    for _, j in ipairs(jobs) do keep[j] = true; end
    for j in pairs(store.me.subs) do if not keep[j] then store.me.subs[j] = nil; end end
    for j in pairs(store.me.gear) do if not keep[j] then store.me.gear[j] = nil; end end
    if sel_job and not keep[sel_job] then sel_job = nil; end
    changed();
end

--- A grid of job buttons; picked ones are lit and numbered in pick order. setter(new_list).
--- skip: a job not offered (shown dim); max: at most this many picked.
local function job_grid(id, list, setter, col, skip, max)
    local rank = {};
    for i, j in ipairs(list) do rank[j] = i; end
    for i, j in ipairs(data.JOBS) do
        if (i - 1) % 8 ~= 0 then imgui.SameLine(); end
        local on = rank[j] ~= nil;
        local off = (j == skip) or (not on and max and #list >= max);
        if on then
            imgui.PushStyleColor(ImGuiCol_Button, col or C.on);
            imgui.PushStyleColor(ImGuiCol_Text, { 1, 1, 1, 1 });
        else
            imgui.PushStyleColor(ImGuiCol_Button, C.field);
            imgui.PushStyleColor(ImGuiCol_Text, off and vc.alpha(C.mute, 0.5) or C.dim);
        end
        local label = on and ('%s  %d'):format(j, rank[j]) or j;
        if imgui.Button(label .. '##' .. id .. j, { z(62), z(26) }) and not off then
            local nl = store.copy(list);
            if on then table.remove(nl, rank[j]); else nl[#nl + 1] = j; end
            setter(nl);
        end
        imgui.PopStyleColor(2);
        if j == skip then tip('Your main job'); elseif off then tip(('Up to %d'):format(max)); end
    end
    return rank;
end

local GEAR_OPTS = { { 'B', 'BIS' }, { 'G', 'GOOD' }, { 'T', 'TEMU' } };

-- Your Order's columns (x at 100% scale, from the row's left edge)
local COL = { job = 22, gear = 84, sub = 246, up = 426, down = 486, x = 558 };
local gear_w = 140;   -- the gear switch's width at 100% (measured each frame)

--- A button with a small up or down arrow before its label. Returns clicked.
local function arrow_button(id, label, up, w)
    pcall(imgui.PushStyleVar, ImGuiStyleVar_ButtonTextAlign, { 0.8, 0.5 });
    local clicked = imgui.Button(label .. '##ar' .. id, { z(w), 0 });
    pcall(imgui.PopStyleVar, 1);
    pcall(function()
        local x0, y0 = vc.xy(imgui.GetItemRectMin());
        local _, y1 = vc.xy(imgui.GetItemRectMax());
        local cx, cy, s = x0 + z(12), (y0 + y1) / 2, z(4.5);
        local col = vc.u32(imgui.IsItemHovered() and C.text or C.acc);
        local dl = imgui.GetWindowDrawList();
        if up then dl:AddTriangleFilled({ cx, cy - s }, { cx + s, cy + s * 0.7 }, { cx - s, cy + s * 0.7 }, col);
        else dl:AddTriangleFilled({ cx - s, cy - s * 0.7 }, { cx + s, cy - s * 0.7 }, { cx, cy + s }, col); end
    end);
    return clicked;
end

local buf_set = { '' };   -- the job set name box

local function sets()
    store.me.sets = store.me.sets or {};
    return store.me.sets;
end

local function find_set(name)
    for i, st in ipairs(sets()) do if st.name:lower() == name:lower() then return i, st; end end
    return nil;
end

local function save_set(name)
    name = tostring(name or ''):gsub('^%s+', ''):gsub('%s+$', '');
    if name == '' then raid.warn('Type a name for the job set first.'); return; end
    local st = { name = name, jobs = store.copy(store.me.jobs), subs = store.copy(store.me.subs), gear = store.copy(store.me.gear) };
    local i = find_set(name);
    if i then sets()[i] = st; else sets()[#sets() + 1] = st; end
    store.me.set_name = name;
    store.save();
    raid.say(('Saved job set "%s".'):format(name));
end

local function load_set(st)
    store.me.jobs = store.copy(st.jobs or {});
    store.me.subs = store.copy(st.subs or {});
    store.me.gear = store.copy(st.gear or {});
    store.me.set_name = st.name;
    buf_set[1] = st.name;
    sel_job = nil;
    changed();
    raid.say(('Loaded job set "%s".'):format(st.name));
end

local function job_sets_bar()
    if buf_set.init == nil then buf_set[1] = store.me.set_name or ''; buf_set.init = true; end
    imgui.TextColored(C.dim, 'Job set');
    imgui.SameLine(z(70));
    input('##setname', buf_set, 180, 'name, e.g. Sortie or Dynamis');
    imgui.SameLine();
    if vc.button('Save##set', 'primary') then save_set(buf_set[1]); end
    tip('Saves your jobs, gear and subjobs under this name (same name = update it)');
    imgui.SameLine();
    local list = sets();
    local cur = store.me.set_name;
    if vc.button(((cur and cur ~= '') and ('Load: ' .. cur) or 'Load a saved set') .. '  v##setl') then imgui.OpenPopup('setp'); end
    if imgui.BeginPopup('setp') then
        imgui.TextColored(C.teal, 'Saved job sets');
        if #list == 0 then imgui.TextColored(C.mute, '  none yet: type a name and Save'); end
        for i, st in ipairs(list) do
            if imgui.Selectable(('%s   (%d jobs)##st%d'):format(st.name, #(st.jobs or {}), i), st.name == cur) then load_set(st); end
            tip(data.signup_pretty(st.jobs, st.subs, st.gear));
        end
        imgui.EndPopup();
    end
    local i = find_set(buf_set[1] or '');
    if i then
        imgui.SameLine();
        if vc.button('Delete##set', 'danger') then
            table.remove(list, i);
            if store.me.set_name == buf_set[1] then store.me.set_name = nil; end
            store.save();
        end
        tip('Deletes the saved set "' .. buf_set[1] .. '"');
    end
end

local buf_leader = { '' };   -- who "Send to leader" goes to

--- Send my jobs: by tell to the raid leader, or posted in party chat.
local function send_bar()
    local known, known_id = raid.known_leader();
    if buf_leader[1] == '' and known then buf_leader[1] = known; end
    imgui.TextColored(C.dim, 'Send jobs');
    imgui.SameLine(z(70));
    input('##leader', buf_leader, 180, 'raid leader\'s name');
    tip('The raid leader: filled in from the last raid check or assignment');
    imgui.SameLine();
    if vc.button('Send to raid leader##sendl', 'primary') then
        local id = (known and raid.cap(buf_leader[1]) == known) and known_id or nil;
        if raid.send_jobs(buf_leader[1], id) then ui.watch_send(); end
    end
    tip('Tells the leader your jobs, gear and subjobs. Their addon adds you to their raid.');
    imgui.SameLine();
    if vc.button('Post in party chat##sendp') then raid.post_jobs_party(); end
    tip('Posts your jobs in party chat for everyone to read (a leader in the party with the addon registers you too)');
end

local buf_pair = { nil };   -- My Jobs: your main / alt

--- Your other character: the leader's auto-fill puts the two of you in the same party.
local function pair_bar()
    if buf_pair[1] == nil then buf_pair[1] = raid.my_pair(); end
    imgui.TextColored(C.dim, 'Main / alt');
    imgui.SameLine(z(70));
    if input('##mypair', buf_pair, 180, 'your other character') then raid.set_my_pair(buf_pair[1]); end
    tip('Your other character (your main or your alt). It goes with your jobs, and auto-assign puts the two of you\n'
        .. 'in the same party, each on the job that suits the party best. Setting it on one character is enough.');
    local other = raid.my_pair();
    imgui.SameLine();
    if other ~= '' then
        imgui.TextColored(C.teal, ('Same party as %s'):format(other));
        imgui.SameLine();
        if vc.button('Clear##pairclr') then buf_pair[1] = ''; raid.set_my_pair(''); end
        tip('No main / alt: auto-assign places you on your own');
    else
        imgui.TextColored(C.mute, 'none: you are placed on your own');
    end
end

local function page_jobs()
    vc.title('My Jobs', 'the jobs you are willing to play, best first');
    local jobs = store.me.jobs;
    job_sets_bar();
    send_bar();
    pair_bar();

    vc.section('1  PICK YOUR MAIN JOBS', ('%d picked'):format(#jobs));
    local rank = job_grid('jb', jobs, function (nl)
        if #nl > #jobs then sel_job = nl[#nl]; end   -- a job just added: pick its subjobs next
        set_jobs(nl);
    end);
    imgui.Dummy({ 1, z(4) });
    imgui.TextColored(C.dim, 'Add:');
    for _, g in ipairs(data.JOB_GROUPS) do
        imgui.SameLine();
        if vc.button(g[1] .. '##grp') then
            local nj = store.copy(jobs);
            for _, j in ipairs(g[2]) do if not rank[j] then nj[#nj + 1] = j; end end
            set_jobs(nj);
        end
        tip(table.concat(g[2], ' '));
    end
    imgui.SameLine();
    if vc.button('Clear##jobs', 'danger') then set_jobs({}); end

    vc.section('2  YOUR ORDER, GEAR AND SUBJOBS', 'first = most wanted');
    if #jobs == 0 then
        vc.note('Click jobs above. The order you pick them in is your preference: auto-assign tries your first job first.');
    end
    if #jobs > 0 then   -- column headings, lined up with the rows below
        local hx = imgui.GetCursorPosX();
        -- each heading centred over its column: x and width at 100% (the gear switch is measured)
        local function head(text, x, w, first)
            local tw = vc.xy(imgui.CalcTextSize(text));
            local at = hx + z(x) + math.max(0, (z(w) - tw) / 2);
            if first then imgui.SetCursorPosX(at); else imgui.SameLine(at); end
            imgui.TextColored(C.mute, text);
        end
        head('#', 0, 16, true);
        head('Job', COL.job, 52);
        head('Gear', COL.gear, gear_w);
        head('Sub Jobs', COL.sub, 170);
        head('Preference', COL.up, COL.down - COL.up + 66);
    end
    for i, j in ipairs(jobs) do
        local on = sel_job == j;
        local x0 = imgui.GetCursorPosX();
        imgui.TextColored(C.mute, ('%2d'):format(i));
        imgui.SameLine(x0 + z(COL.job));
        -- the job itself: a drop-down to change it (a job already in the list swaps places)
        imgui.PushStyleColor(ImGuiCol_Button, C.field);
        imgui.PushStyleColor(ImGuiCol_Text, on and C.acc or (i == 1 and C.gold or C.text));
        if imgui.Button(j .. '  v##jd' .. i, { z(52), 0 }) then imgui.OpenPopup('jdp' .. i); sel_job = j; end
        imgui.PopStyleColor(2);
        tip('Change this job (also opens its subjobs)');
        if imgui.BeginPopup('jdp' .. i) then
            imgui.TextColored(C.teal, ('Change %s to'):format(j));
            for k, nj in ipairs(data.JOBS) do
                if (k - 1) % 6 ~= 0 then imgui.SameLine(); end
                local at = rank[nj];
                local lbl = (at and nj ~= j) and ('%s %d'):format(nj, at) or nj;
                if imgui.Selectable(lbl .. '##jo' .. i .. nj, nj == j, 0, { z(44), 0 }) and nj ~= j then
                    local list = store.copy(jobs);
                    if at then
                        list[i], list[at] = list[at], list[i];   -- already listed: swap the two places
                    else
                        list[i] = nj;                            -- new job: takes this place, gear and subjobs
                        store.me.gear[nj] = store.me.gear[j];
                        local carried = {};
                        for _, sj in ipairs(store.me.subs[j] or {}) do if sj ~= nj then carried[#carried + 1] = sj; end end
                        store.me.subs[nj] = carried;
                        if sel_job == j then sel_job = nj; end
                    end
                    set_jobs(list);
                end
                if at and nj ~= j then tip(('Already #%d: swaps places'):format(at)); end
            end
            imgui.EndPopup();
        end
        imgui.SameLine(x0 + z(COL.gear));
        local gx = vc.screen_pos();
        local g = vc.seg('gear' .. j, GEAR_OPTS, store.me.gear[j]);
        if g then store.me.gear[j] = g; changed(); end
        gear_w = (vc.xy(imgui.GetItemRectMax()) - gx) / vc.scale();   -- for centring the Gear heading
        tip('How well geared you are on ' .. j);
        imgui.SameLine(x0 + z(COL.sub));
        local subs = store.me.subs[j] or {};
        if on then imgui.PushStyleColor(ImGuiCol_Button, C.seg); imgui.PushStyleColor(ImGuiCol_Text, C.acc); end
        if imgui.Button(((#subs > 0) and ('/' .. table.concat(subs, '/')) or 'pick subjobs') .. '##sb' .. i, { z(170), 0 }) then
            if on then sel_job = nil; else sel_job = j; end
        end
        if on then imgui.PopStyleColor(2); end
        tip(on and 'Close the subjob picker' or ('Pick the subjobs you can use on ' .. j .. ' (up to 5)'));
        imgui.SameLine(x0 + z(COL.up));
        if i > 1 then
            if arrow_button('u' .. i, 'Up', true, 54) then
                local nj = store.copy(jobs); nj[i], nj[i - 1] = nj[i - 1], nj[i]; set_jobs(nj);
            end
            tip('Move ' .. j .. ' up (more wanted)');
        else imgui.Dummy({ z(54), 1 }); end
        imgui.SameLine(x0 + z(COL.down));
        if i < #jobs then
            if arrow_button('d' .. i, 'Down', false, 66) then
                local nj = store.copy(jobs); nj[i], nj[i + 1] = nj[i + 1], nj[i]; set_jobs(nj);
            end
            tip('Move ' .. j .. ' down (less wanted)');
        else imgui.Dummy({ z(66), 1 }); end
        imgui.SameLine(x0 + z(COL.x));
        if imgui.Button('X##x' .. i, { z(26), 0 }) then
            local nj = store.copy(jobs); table.remove(nj, i); set_jobs(nj);
        end
        tip('Remove ' .. j);

        -- the subjob picker opens right under the job it is for
        if on then
            pcall(imgui.Indent, z(24));
            imgui.Dummy({ 1, z(2) });
            imgui.TextColored(C.teal, ('Subjobs for %s'):format(j));
            imgui.SameLine();
            imgui.TextColored(C.mute, ('%d / %d  -  best first'):format(#subs, data.MAX_SUBS));
            imgui.SameLine();
            if vc.button('Done##sjd') then sel_job = nil; end
            imgui.SameLine();
            if #subs > 0 and vc.button('Clear all##sjc', 'danger') then store.me.subs[j] = {}; changed(); end
            job_grid('sj' .. j, subs, function (nl) store.me.subs[j] = nl; changed(); end, C.teal, j, data.MAX_SUBS);
            imgui.Dummy({ 1, z(6) });
            pcall(imgui.Unindent, z(24));
        end
    end
    if #jobs > 0 then
        vc.note(('Rate your gear on each job, and click its subjob button to pick up to %d subjobs for it.'):format(data.MAX_SUBS));
    end

    vc.section('RAID CHECK');
    local p = raid.pending;
    if p and not p.join then
        imgui.TextColored(C.gold, ('%s is running a raid check for %s.'):format(p.leader, p.fight or 'a raid'));
        if vc.button('Send my jobs to ' .. p.leader, 'primary') then raid.reply(p); end
    else
        local lr = store.me.last_reply;
        local txt, col = send_status_line();
        if txt then
            pcall(imgui.PushTextWrapPos, 0);
            imgui.TextColored(col, txt);
            pcall(imgui.PopTextWrapPos);
        elseif lr then
            if lr.confirmed then
                imgui.TextColored(C.good, ('Last sent to %s (raid %s): confirmed, all %d tells received  -  %s.'):format(
                    lr.leader, lr.id, tonumber(lr.n) or 0, os.date('%m/%d %H:%M', lr.confirmed)));
            else
                imgui.TextColored(C.dim, ('Last sent to %s (raid %s): not confirmed.'):format(lr.leader, lr.id));
            end
        end
        vc.note('Your jobs are saved for this character. When a leader runs a raid check you will be asked to confirm them (Settings can make it automatic).');
    end
end

--- What the member's role is, for the headline: text, colour, whether a job check applies.
local function my_role(m)
    if m.standby then
        return ('STANDBY  #%d'):format(m.standby), true;
    elseif m.party == data.OH then
        return 'OUTSIDE HEAL', true;
    elseif m.party == data.OA then
        return 'OUTSIDE ADD', true;
    elseif m.party then
        return ('PARTY %d'):format(m.party), true;
    elseif m.unassigned_me then
        return 'UNASSIGNED', false;
    end
    return nil;
end

--- One list of members (a party, standby or outside heal) on My Assignment.
local function member_rows(members, first)
    if #members == 0 then imgui.TextColored(C.mute, '  nobody'); return; end
    for i, mem in ipairs(members) do
        local me = mem.name == raid.my_name();
        imgui.TextColored(C.mute, ('%2d'):format(i + (first or 1) - 1));
        if mem.name == '' then
            imgui.SameLine(z(30));
            imgui.TextColored(C.mute, ('(open)  %s'):format(mem.job or ''));
        else
            imgui.SameLine(z(30));
            imgui.TextColored(me and C.acc or C.text, mem.name);
            imgui.SameLine(z(170));
            imgui.TextColored(me and C.acc or C.dim, mem.job or '');
            if (mem.sub or '') ~= '' then
                imgui.SameLine(z(215));
                imgui.TextColored(me and C.acc or C.teal, '/ ' .. mem.sub);
            end
        end
    end
end

local zerg_card;   -- (defined with the Zerg page, below)
--- My party's leader, and the others posted in my party (not me): lead (or nil), { { name, job, sub } }.
--- The leader's own copy gets no tell from itself, so it reads its own raid board.
local function my_party_lead(m)
    local me = raid.my_name();
    local lead = m.party_leader;
    if lead == '' then lead = nil; end
    local r = raid.get();
    if lead == nil and r and r.id == m.id and m.party and raid.can_lead(m.party) then
        lead = raid.party_leader(m.party);
    end
    local members = {};
    local party = m.party and m.parties and m.parties[tostring(m.party)];
    -- the leader's [RR:LDR] invite list for this party is the newest word on who is in it (a party that
    -- changed after the post is not always sent to chat again); jobs come from the board copy
    if type(m.invite) == 'table' and #m.invite > 0 and (m.lead_party == nil or m.lead_party == m.party) then
        local jobs = {};
        for _, x in ipairs(party and party.members or {}) do if (x.name or '') ~= '' then jobs[x.name] = x; end end
        for _, n in ipairs(m.invite) do
            if n ~= me then members[#members + 1] = jobs[n] or { name = n, job = '', sub = '' }; end
        end
        return lead, members;
    end
    if party then
        for _, x in ipairs(party.members or {}) do
            if (x.name or '') ~= '' and x.name ~= me then members[#members + 1] = x; end
        end
    end
    return lead, members;
end

--- The party leader lines: the leader sees who to invite (name and job); everyone else, who leads.
local function draw_party_lead(m)
    if m.party == nil or not raid.can_lead(m.party) then return; end   -- standby: no party leader
    local me = raid.my_name();
    local lead, members = my_party_lead(m);
    if lead and lead == me then
        imgui.TextColored(C.gold, #members > 0 and ('You are the party leader: invite these %d'):format(#members)
            or 'You are the party leader (no one else in your party yet)');
        local x0 = imgui.GetCursorPosX();
        -- who is already in your party (same party of the alliance) needs no invite
        local ally = raid.alliance();
        local mine = ally[me] and ally[me].block or nil;
        local todo, busy = {}, {};   -- to invite; in another party of the alliance (asked to leave it first)
        local where = (m.label and m.label ~= '') and ('Party %d (%s)'):format(m.party, m.label) or ('Party ' .. tostring(m.party));
        for _, x in ipairs(members) do
            local a = ally[x.name];
            local here = a ~= nil and mine ~= nil and a.block == mine;
            local other = a ~= nil and mine ~= nil and a.block ~= mine;
            -- not in the alliance: the search server says if they are in a party (looked up quietly)
            local sr, looking;
            if not here and not other then
                raid.sea_check({ x.name });
                sr, looking = raid.sea_result(x.name);
            end
            imgui.SetCursorPosX(x0 + z(12));
            pcall(imgui.AlignTextToFramePadding);
            imgui.TextColored(here and C.good or C.text, x.name);
            if (x.job or '') ~= '' then
                imgui.SameLine(x0 + z(120));
                imgui.TextColored(C.dim, x.job .. (((x.sub or '') ~= '') and ('/' .. x.sub) or ''));
            end
            imgui.SameLine(x0 + z(200));
            if not here and not other then
                local words, col = raid.sea_words(sr);
                if looking and sr == nil then words, col = 'checking...', 'dim'; end
                imgui.TextColored(C[col] or C.dim, words);
                tip('From the search server (like /sea, but quiet): checked about once a minute');
                imgui.SameLine(x0 + z(320));
            end
            if here then
                imgui.TextColored(C.good, 'in your party');
            elseif other then
                busy[#busy + 1] = x.name;
                if vc.button('Ask to leave##lv' .. x.name) then raid.ask_leave({ x.name }, where); end
                tip(('%s is in party %d of the alliance: this tells them to leave it, then Invite them'):format(x.name, a.block or 0));
                imgui.SameLine();
                if vc.button('Invite##inv' .. x.name) then raid.invite({ x.name }); end
                tip('Invites ' .. x.name .. ' (works once they have left their party)');
            elseif sr and sr.state == 'online' and sr.party then
                todo[#todo + 1] = x.name;
                if vc.button('Ask to leave##lv' .. x.name) then raid.ask_leave({ x.name }, where); end
                tip(x.name .. ' is in a party: this tells them to leave it, then Invite them');
                imgui.SameLine();
                if vc.button('Invite##inv' .. x.name) then raid.invite({ x.name }); end
                tip('Invites ' .. x.name .. ' (works once they have left their party)');
            else
                todo[#todo + 1] = x.name;
                if vc.button('Invite##inv' .. x.name) then raid.invite_checked({ x.name }, where); end
                tip('Checks ' .. x.name .. ' on the search server, then invites them (in a party: tells them to leave it instead)');
            end
        end
        if #todo + #busy > 0 then
            imgui.SetCursorPosX(x0 + z(12));
            if vc.button(('Invite all (%d)##invall'):format(#todo + #busy), 'primary') then
                if #busy > 0 then raid.ask_leave(busy, where); end
                if #todo > 0 then raid.invite_checked(todo, where); end
            end
            tip((#todo > 0 and ('Checks each on the search server: in a party = told to leave it, offline = skipped, the rest invited:\n' .. table.concat(todo, ', ')) or '')
                .. (#busy > 0 and ((#todo > 0 and '\n' or '') .. 'Tells these to leave their party first (then Invite them):\n' .. table.concat(busy, ', ')) or ''));
        end
    elseif lead then
        imgui.TextColored(C.acc, ('Your party leader: %s (they will invite you)'):format(lead));
    else
        imgui.TextColored(C.mute, 'No party leader picked for your party.');
    end
end

--- Jobs sent and nothing posted back yet: the old assignment is not shown, just this.
local function draw_waiting(w, size)
    big('Standby for Party and Role Assignment', C.gold, size or 22);
    imgui.TextColored(C.dim, w.leader and ('Your jobs went to %s. Your party and job show here when they post assignments.'):format(w.leader)
        or 'Your jobs are sent. Your party and job show here when the leader posts assignments.');
    if send_status_line then
        local txt, col = send_status_line();
        if txt then imgui.TextColored(col or C.mute, txt); end
    end
end

local function page_mine()
    vc.title('My Assignment');
    local m = raid.mine();
    if zerg_card then zerg_card(); end
    local w = raid.waiting();
    if w then
        draw_waiting(w, 26);
        if vc.button('Clear##clrwait') then raid.clear_mine(); end
        tip('Stops waiting for the post from this leader (for a raid that is over)');
        return;
    end
    if m == nil or m.id == nil then
        vc.note('No assignment yet. When your leader posts assignments it shows up here (and pops up, if Settings allow).');
        return;
    end
    imgui.TextColored(C.dim, ('%s  -  leader %s'):format(m.fight or 'Raid', m.leader or '?'));
    imgui.SameLine();
    if vc.button('Clear##clrmine') then raid.clear_mine(); return; end
    tip('Forgets this assignment (for a raid that is over)');
    local head, has_job = my_role(m);
    if head == nil then
        vc.note('Assignments are out, but you are not in them yet. Ask the leader, or /tell them !rr to check.');
    elseif not has_job then
        big(head, C.mute, 30);
        vc.note('You are registered but have no role in this raid yet. Stay close: the leader may still place you.');
    else
        big(('%s  -  %s'):format(head, data.job_sub(m.job or '?', m.sub)), C.gold, 30);
        if m.label and m.label ~= '' and not m.standby and m.party ~= data.OH and m.party ~= data.OA then imgui.TextColored(C.teal, m.label); end
        if m.standby then vc.note('You are on standby: stay ready on that job. The leader will call you in if a slot opens.'); end
        if m.party == data.OH then vc.note('You heal from outside the alliance: do not join a party.'); end
        if m.party == data.OA then vc.note('You are in the outside add group: do not join the alliance.'); end
        draw_party_lead(m);
        vc.stat('Main job', m.job or '?', C.gold, 90);
        vc.stat('Sub job', (m.sub or '') ~= '' and m.sub or 'your choice', (m.sub or '') ~= '' and C.teal or C.mute, 90);
        local cur, cur_sub = raid.my_job(), raid.my_sub();
        local ok = cur == m.job and ((m.sub or '') == '' or cur_sub == m.sub);
        local now = data.job_sub(cur or '?', cur_sub);
        if ok then imgui.TextColored(C.good, ('You are on %s.'):format(now));
        else imgui.TextColored(C.bad, ('You are on %s: change to %s.'):format(now, data.job_sub(m.job or '?', m.sub))); end
    end

    imgui.Dummy({ 1, z(4) });
    if head then
        if m.acked then imgui.TextColored(C.good, 'You told the leader you have seen it.');
        elseif vc.button('Got it - tell the leader', 'primary') then raid.ack(); end
    end

    -- the raid two sections to a row, as on the Raid Board:
    -- Party 1 | Party 2, Party 3 | Outside Heal, Standby | Outside Add, then Unassigned
    local parties = m.parties or {};
    if rawget(m, 'board_stale') then
        vc.note('The leader changed the board after posting it, and only the people moved were told. Your own line is current; the other names below may be out of date until the leader posts again.');
    end
    local gap = z(14);
    local colw = math.floor((vc.avail_w() - gap) / 2);
    local lh = z(20);
    pcall(function() lh = imgui.GetTextLineHeightWithSpacing(); end);
    local box_h = z(40) + data.SLOTS * lh;
    local function box(id, title, members, from)
        imgui.PushStyleColor(ImGuiCol_ChildBg, { 0, 0, 0, 0 });
        local open = imgui.BeginChild('##mbox' .. id, { colw, box_h }, false,
            bit.bor(ImGuiWindowFlags_NoScrollbar or 0, ImGuiWindowFlags_NoScrollWithMouse or 0));
        if open then
            if not vc.has_fonts() then pcall(imgui.SetWindowFontScale, vc.scale()); end
            vc.safe(function ()
                local list = {};
                for i = from, math.min(#members, from + data.SLOTS - 1) do list[#list + 1] = members[i]; end
                local named = 0;
                for _, mem in ipairs(list) do if mem.name ~= '' then named = named + 1; end end
                vc.section(title, ('%d'):format(named));
                member_rows(list, from);
            end);
        end
        imgui.EndChild();
        imgui.PopStyleColor(1);
    end
    local function party_box(p)
        local party = parties[tostring(p)];
        local members = party and party.members or {};
        if p == data.OH then return box('oh', 'OUTSIDE HEAL', members, 1); end
        if p == data.OA then return box('oa', 'OUTSIDE ADD', members, 1); end
        return box('p' .. p, ('PARTY %d  %s'):format(p, ((party and party.label) or ''):upper()), members, 1);
    end
    local sb = parties[tostring(data.SB)];
    local sbm = sb and sb.members or {};
    party_box(1); imgui.SameLine(0, gap); party_box(2);
    party_box(3); imgui.SameLine(0, gap); party_box(data.OH);
    box('sb1', 'STANDBY', sbm, 1); imgui.SameLine(0, gap); party_box(data.OA);

    local un = m.unassigned or {};
    vc.section('UNASSIGNED', ('%d'):format(#un));
    if #un == 0 then imgui.TextColored(C.mute, '  nobody'); end
    for i, name in ipairs(un) do
        imgui.TextColored(C.mute, ('%2d'):format(i));
        imgui.SameLine(z(30));
        imgui.TextColored(name == raid.my_name() and C.acc or C.text, name);
    end
end

--------------------------------------------------------------------------------
-- Leader pages
--------------------------------------------------------------------------------
local sel_start = 1;   -- the fight picked in the drop-down

local function start_picker()
    local fights = store.fights;
    vc.note('Pick a fight to start a raid. You can change the composition on the board, and save it on Fights.');
    if #fights == 0 then
        imgui.TextColored(C.mute, 'No fights saved yet.');
        if vc.button('Open Fights##stnone') then win.page = 'fights'; end
        return;
    end
    if sel_start > #fights or sel_start < 1 then sel_start = 1; end
    local f = fights[sel_start];
    pcall(imgui.AlignTextToFramePadding);
    imgui.TextColored(C.dim, 'Fight');
    imgui.SameLine();
    if imgui.Button(vc.fit_text(f.name, z(270)) .. '  v##stpick', { z(300), 0 }) then imgui.OpenPopup('##st_pick'); end
    tip('Pick any saved fight');
    if imgui.BeginPopup('##st_pick') then
        for i, x in ipairs(fights) do
            local np = #(x.parties or {});
            if imgui.Selectable(('%s%s   (%d part%s)##stp%d'):format(x.fav == true and '* ' or '', x.name, np, np == 1 and 'y' or 'ies', i), i == sel_start) then
                sel_start = i;
            end
        end
        imgui.EndPopup();
    end
    imgui.SameLine();
    if vc.button('Start raid##stgo', 'primary') then
        raid.start(f, false);
        win.page = 'board';
    end
    tip('Starts a raid with ' .. f.name);

    vc.section('FAVORITES', 'tick Favorite on a fight (Fights) to list it here');
    local any = false;
    for i, x in ipairs(fights) do
        if x.fav == true then
            any = true;
            if vc.button(('Start: %s##stf%d'):format(x.name, i)) then
                raid.start(x, false);
                win.page = 'board';
            end
        end
    end
    if not any then vc.note('No favorites yet: open Fights, pick a fight and tick Favorite to start it here with one click.'); end
end

local function status_of(name, job, sub, ally)
    local a = ally[name];
    if a == nil then return 'not in alliance', C.mute; end
    local now = 'on ' .. data.job_sub(a.job or '?', a.sub);
    if job ~= '' and a.job and a.job ~= job then return now, C.bad; end
    if (sub or '') ~= '' and a.sub and a.sub ~= sub then return now, C.bad; end
    return now .. (a.block and ('  pt ' .. a.block) or ''), C.good;
end

--- The subjob picker for an assigned slot: the member's own subjobs first. Returns a job, '' (none) or nil.
local function sub_picker(id, cell, m, w)
    local picked = nil;
    imgui.PushStyleColor(ImGuiCol_Text, (cell.sub or '') ~= '' and C.teal or C.mute);
    if imgui.Button(((cell.sub or '') ~= '' and ('/' .. cell.sub) or '/sub') .. '##sp' .. id, { z(w or 52), 0 }) then imgui.OpenPopup('spp' .. id); end
    imgui.PopStyleColor(1);
    tip('Subjob for this slot');
    if imgui.BeginPopup('spp' .. id) then
        local subs = data.subs_of(m, cell.job);
        imgui.TextColored(C.teal, ('Their subjobs for %s'):format(cell.job));
        if #subs == 0 then imgui.TextColored(C.mute, '  none registered'); end
        for _, j in ipairs(subs) do
            if j ~= cell.job and imgui.Selectable(j .. '##ms' .. id, cell.sub == j) then picked = j; end
        end
        imgui.Separator();
        imgui.TextColored(C.mute, 'Any job');
        for i, j in ipairs(data.JOBS) do
            if (i - 1) % 6 ~= 0 then imgui.SameLine(); end
            if imgui.Selectable(j .. '##as' .. id, cell.sub == j, 0, { z(34), 0 }) then picked = j; end
        end
        imgui.Separator();
        if imgui.Selectable('(their choice)##ns' .. id) then picked = ''; end
        imgui.EndPopup();
    end
    return picked;
end

--- One section of the Raid Board (a party, standby or outside heal), compact enough for two side by side.
--- Columns: slot | needs | member (coloured by status; hover for details) | job | /sub | lock | ready
local function draw_party(r, p, ally, from, to)
    local party = r.comp[p];
    from, to = from or 1, to or data.SLOTS;
    local blocks, n_in, nf = {}, 0, 0;
    for s = from, to do
        local c = r.assign[p][s];
        if c.name ~= '' then
            nf = nf + 1;
            local a = ally[c.name];
            if a then blocks[a.block] = true; n_in = n_in + 1; end
        end
    end
    local nb = 0; for _ in pairs(blocks) do nb = nb + 1; end
    local function place_name(q)
        local c = r.comp[q];
        if c.standby then return 'Standby'; end
        if c.outside_add then return 'Outside Add'; end
        if c.outside then return 'Outside Heal'; end
        local lbl = c.label or '';
        return ('Party %d%s'):format(q, (lbl ~= '' and lbl ~= ('Party ' .. q)) and ('  ' .. lbl) or '');
    end
    if party.standby then
        vc.section('STANDBY  v', ('%d/%d  -  in this order'):format(nf, to - from + 1));
    elseif party.outside_add then
        vc.section('OUTSIDE ADD  v', ('%d/%d  -  outside the alliance'):format(nf, data.SLOTS));
    elseif party.outside then
        vc.section('OUTSIDE HEAL  v', ('%d/%d  -  outside the alliance'):format(nf, data.SLOTS));
    else
        local right = ('%d/%d'):format(nf, data.SLOTS);
        if nb > 1 then right = right .. '  -  split up';
        elseif n_in > 0 and n_in == nf then right = right .. '  -  together';
        elseif n_in > 0 then right = right .. ('  -  %d in ally'):format(n_in); end
        vc.section(('PARTY %d  %s  v'):format(p, (party.label or ''):upper()), right);
    end
    -- click the section's title: pick which section's slot jobs and members go here (the two swap)
    local here = place_name(p);
    local hov = false;
    pcall(function() hov = imgui.IsItemHovered(); end);
    if hov then
        tip('Click to swap: pick the section whose slot jobs and members should be ' .. here .. ' instead');
        local clicked = false;
        pcall(function() clicked = imgui.IsMouseClicked(0); end);
        if clicked then imgui.OpenPopup('##pswap' .. p); end
    end
    if imgui.BeginPopup('##pswap' .. p) then
        imgui.TextColored(C.dim, here .. ' gets the slot jobs and members of:');
        for q = 1, data.LAST do
            local n = 0;
            for _, c in ipairs(r.assign[q] or {}) do if c.name ~= '' then n = n + 1; end end
            local text = ('%s  (%d member%s)'):format(place_name(q), n, n == 1 and '' or 's');
            if imgui.Selectable(text .. '##psw' .. p .. '_' .. q, q == p) and q ~= p then
                raid.swap_parties(p, q);
            end
        end
        imgui.EndPopup();
    end

    local base = imgui.GetCursorPosX();
    local X = { num = 18, req = 36, mem = 110, job = 212, sub = 246, lock = 294, ready = 332 };
    local lead = raid.can_lead(p) and raid.party_leader(p) or nil;
    for s = from, to do
        local id = p .. '_' .. s;
        local c = r.assign[p][s];
        local mem = r.roster[c.name];
        -- party leader: a small check box (one per party; not standby)
        if raid.can_lead(p) and c.name ~= '' then
            local bs = z(13);
            local y0 = imgui.GetCursorPosY();
            local fh = z(22);
            pcall(function() fh = imgui.GetFrameHeight(); end);
            pcall(imgui.SetCursorPosY, y0 + math.max(0, (fh - bs) / 2));
            local bx, by = vc.screen_pos();
            if imgui.InvisibleButton('##ld' .. id, { bs, bs }) then raid.set_party_leader(p, c.name); end
            local hov, on = imgui.IsItemHovered(), (lead == c.name);
            pcall(function()
                local dl = imgui.GetWindowDrawList();
                if on then dl:AddRectFilled({ bx, by }, { bx + bs, by + bs }, vc.u32(C.acc), z(3)); end
                dl:AddRect({ bx, by }, { bx + bs, by + bs }, vc.u32((on or hov) and C.acc or C.dim), z(3), 0, 1.2);
                if on then
                    local e = bs / 4;
                    local col = vc.u32(C.bg);
                    dl:AddLine({ bx + e * 0.9, by + bs / 2 }, { bx + e * 1.8, by + bs / 2 + e }, col, 1.8);
                    dl:AddLine({ bx + e * 1.8, by + bs / 2 + e }, { bx + e * 3.2, by + e * 1.1 }, col, 1.8);
                end
            end);
            tip(on and (c.name .. ' is the party leader: when you post, they are told to invite the others, and the others that ' .. c.name .. ' will invite them. Click to clear.')
                or ('Make ' .. c.name .. ' the party leader (they invite the rest of the party when you post)'));
            imgui.SameLine(base + z(X.num));
            pcall(imgui.SetCursorPosY, y0);
        else
            imgui.SetCursorPosX(base + z(X.num));
        end
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(C.mute, tostring(s));
        imgui.SameLine(base + z(X.req));
        local nr = req_picker(id, party.slots[s], 70);
        if nr ~= nil then
            local who = c.name;
            local res = raid.set_req(p, s, nr);
            if res == 'forced' then
                raid.warn(('%s did not list %s: they are put on it anyway (locked).'):format(who, data.req_label(nr)));
            elseif res == 'cleared' then
                raid.say(('%s cannot play %s: the slot is open again.'):format(who, data.req_label(nr)));
            end
        end
        imgui.SameLine(base + z(X.mem));
        -- the member's colour says where they stand: green ready to go, red wrong job, grey not in the alliance
        local st, col = nil, nil;
        if c.name ~= '' then st, col = status_of(c.name, c.job, c.sub, ally); end
        local pick = member_picker(id, p, s, 98, (col == C.mute) and C.text or col);
        if c.name ~= '' then
            local gl = data.gear_label(data.gear_of(mem, c.job));
            tip(('%s  -  %s%s\n%s%s'):format(c.name, data.job_sub(c.job, c.sub), gl ~= '' and ('  (' .. gl .. ')') or '', st,
                (mem and mem.ack) and '\nhas seen the assignment' or ''));
        end
        if pick ~= nil then raid.set_slot(p, s, pick); end
        imgui.SameLine(base + z(X.job));
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(c.job ~= '' and C.gold or C.mute, c.job ~= '' and c.job or '');
        if c.name ~= '' then
            imgui.SameLine(base + z(X.sub));
            local lacks = (c.sub or '') ~= '' and mem ~= nil and not data.has_sub(mem, c.job, c.sub);
            if lacks then imgui.PushStyleColor(ImGuiCol_Border, C.bad); imgui.PushStyleVar(ImGuiStyleVar_FrameBorderSize, 1); end
            local ns = sub_picker(id, c, mem, 44);
            if lacks then imgui.PopStyleVar(1); imgui.PopStyleColor(1); tip(('%s did not list %s as a subjob for %s'):format(c.name, c.sub, c.job)); end
            if ns ~= nil then c.sub = ns; store.save(); end
            imgui.SameLine(base + z(X.lock));
            local lx, ly = vc.screen_pos();
            local v = vc.switch('lk' .. id, '', c.lock);
            if v ~= nil then c.lock = v; store.save(); end
            -- a small padlock in the switch's free end: shut when locked, open when free
            pcall(function()
                local dl = imgui.GetWindowDrawList();
                local w, h = z(34), z(18);
                local cx = c.lock and (lx + h / 2 + z(1)) or (lx + w - h / 2 - z(1));
                local col = vc.u32(c.lock and C.knob or C.dim);
                local bw, bh = z(8), z(6);
                local by = ly + h / 2 - z(1);
                local sw = z(5);
                local lift = c.lock and 0 or z(2);
                dl:AddRect({ cx - sw / 2 + lift, ly + h / 2 - z(6) - lift }, { cx + sw / 2 + lift, by + z(2) - lift }, col, z(2.5), 0, z(1.4));
                dl:AddRectFilled({ cx - bw / 2, by }, { cx + bw / 2, by + bh }, col, z(1));
            end);
            -- the tooltip goes by the switch's own box (vc.switch ends on its empty label, not the switch)
            pcall(function()
                local mx, my = vc.xy(imgui.GetMousePos());
                if imgui.IsWindowHovered() and mx >= lx and mx <= lx + z(34) and my >= ly and my <= ly + z(18) then
                    imgui.SetTooltip(c.lock
                        and (c.name .. ' is locked in this job and party: auto-assign and Auto-fill will not move them.\nClick to unlock.')
                        or (c.name .. ' is not locked: auto-assign and Auto-fill may move them to another slot or party.\nClick to lock them here.'));
                end
            end);
            -- confirmed: the member clicked Got it on their assignment
            imgui.SameLine(base + z(X.ready));
            local ok = mem and mem.ack;
            local missed = mem and mem.missed and not ok;
            vc.in_font('reg', 13, function ()
                pcall(imgui.AlignTextToFramePadding);
                imgui.TextColored(ok and C.good or (missed and C.gold or C.bad),
                    ok and 'Confirmed' or (missed and 'Not received' or 'Unconfirmed'));
            end);
            tip(ok and (c.name .. ' clicked Got it on their assignment')
                or (missed and (c.name .. ' was offline or zoning when you told them: Post again or tell them by hand'))
                or (c.name .. ' has not confirmed yet (they confirm with Got it after you post)'));
        end
    end
end

local buf_lineup = { '' };
local lineup_note = nil;   -- the last save / load result, shown in the pop-up

--- Raid Board > Lineups: save the board under a name with its fight, or load / delete a saved one.
local function lineups_popup()
    if not imgui.BeginPopup('##lineups') then return; end
    local f = raid.fight_entry();
    imgui.TextColored(C.gold, 'Lineups' .. (f and (' for ' .. f.name) or ''));
    if f == nil then
        imgui.TextColored(C.bad, 'This raid\'s fight is not saved on Fights, so its lineups cannot be kept.');
        imgui.EndPopup();
        return;
    end
    imgui.TextColored(C.dim, 'A lineup keeps the board: the parties, their slot jobs and who plays what.');
    input('##luname', buf_lineup, 200, 'name (empty = today)');
    imgui.SameLine();
    if vc.button('Save board##lusave', 'primary') then
        local _, msg = raid.save_lineup(buf_lineup[1]);
        lineup_note = msg;
        buf_lineup[1] = '';
    end
    tip('Saves the board as a lineup of this fight (the same name replaces it)');
    local list = raid.lineups();
    if #list == 0 then
        imgui.TextColored(C.mute, 'No lineups saved for this fight yet.');
    end
    for i, l in ipairs(list) do
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(C.text, l.name or '?');
        imgui.SameLine(z(170));
        imgui.TextColored(C.dim, ('%s  -  %d people'):format(l.t and os.date('%b %d', l.t) or '', raid.lineup_size(l)));
        imgui.SameLine(z(300));
        if vc.button('Load##lul' .. i, 'primary') then local _, msg = raid.load_lineup(i, true); lineup_note = msg; end
        tip('Puts this lineup on the board, everyone locked in their slot and job. Anyone not signed up yet is\n'
            .. 'signed up with the jobs they had then (a raid check later updates them).');
        imgui.SameLine();
        if vc.button('Signed-up only##lus' .. i) then local _, msg = raid.load_lineup(i, false); lineup_note = msg; end
        tip('The same, but only for people already signed up for this raid: the others\' slots stay open');
        imgui.SameLine();
        if vc.button('x##lud' .. i, 'danger') then raid.delete_lineup(i); lineup_note = 'Deleted ' .. (l.name or '?') .. '.'; break; end
        tip('Deletes this lineup');
    end
    if lineup_note then wrapped(C.teal, lineup_note); end
    imgui.EndPopup();
end

local function page_board()
    local r = raid.get();
    if r == nil then
        vc.title('Raid Board', 'no raid running');
        start_picker();
        return;
    end
    local ally = raid.alliance();
    vc.title(r.fight, ('raid %s'):format(r.id));
    if (r.notes or '') ~= '' then
        imgui.PushStyleColor(ImGuiCol_Text, C.dim);
        pcall(imgui.PushTextWrapPos, 0);
        imgui.Text(r.notes);
        pcall(imgui.PopTextWrapPos);
        imgui.PopStyleColor(1);
    end

    local nreg, filled, total = 0, 0, 0;
    for _ in pairs(r.roster) do nreg = nreg + 1; end
    for p = 1, data.MAX_PARTIES do
        for s = 1, data.SLOTS do
            if r.comp[p].slots[s] ~= '' then total = total + 1; end
            if r.assign[p][s].name ~= '' then filled = filled + 1; end
        end
    end
    local nsb, nun, noh, noa = #raid.standby(), #raid.unassigned(), #raid.members_of(data.OH), #raid.members_of(data.OA);
    imgui.TextColored(C.dim, ('%d registered  -  %d / %d slots filled  -  %d outside heal  -  %d outside add  -  %d standby  -  %d unassigned%s'):format(nreg, filled, total, noh, noa, nsb, nun,
        raid.queue_size() > 0 and ('  -  sending %d line(s)...'):format(raid.queue_size()) or ''));

    local mode = vc.seg('mode', { { 'auto', 'Auto assign' }, { 'manual', 'Manual' } }, r.mode);
    if mode then r.mode = mode; if mode == 'auto' then raid.auto(); end store.save(); end
    tip('Auto: the board refills itself as people register. Manual: you place everyone (Auto-fill still works).');
    imgui.SameLine(); if vc.button('Auto-fill') then raid.auto(); end
    tip('Fills the open (unlocked) slots from the registrations');
    imgui.SameLine(); if vc.button('Clear') then raid.clear_assign(true); end
    tip('Empties the unlocked slots');
    imgui.SameLine(); if vc.button('Post assignments', 'primary') then ask_send('post'); end
    tip('Posts the assignments to ' .. raid.post_target() .. (raid.post_set().tells and ': everyone with a slot gets a tell' or ', and tells members as Settings say') .. ' (you confirm first)');
    imgui.SameLine(0, z(10));
    pcall(imgui.AlignTextToFramePadding);
    imgui.TextColored(C.dim, 'to');
    imgui.SameLine();
    chan_toggles('postto', POST_OPTS, raid.post_set(), raid.toggle_post, 'post');
    -- the session, at the right of the same row
    vc.right(250);
    if vc.button('Lineups##lu') then imgui.OpenPopup('##lineups'); end
    tip('Save this board for the fight, or put a saved one back');
    lineups_popup();
    imgui.SameLine();
    if vc.button('Change fight') then win.page = 'fights'; end
    tip('Pick another fight for this raid (registrations are kept)');
    imgui.SameLine();
    if vc.button('End raid', 'danger') then imgui.OpenPopup('##endraid'); end
    tip('Forgets this raid: its registrations and assignments (yours, and the members ones if you tell them)');
    if imgui.BeginPopup('##endraid') then
        local nm = 0;
        for name in pairs((raid.get() or {}).roster or {}) do if name ~= raid.my_name() then nm = nm + 1; end end
        imgui.TextColored(C.text, 'End this raid? Its registrations and assignments are forgotten.');
        if vc.button(('End and tell members (%d)##yes'):format(nm), 'danger') then raid.end_session(true); imgui.CloseCurrentPopup(); end
        tip('Each signed-up member gets a tell that clears their assignment pop-up and My Assignment');
        imgui.SameLine();
        if vc.button('End quietly##quiet') then raid.end_session(false); imgui.CloseCurrentPopup(); end
        tip('Ends it here only: members keep their saved assignment until they clear it');
        imgui.SameLine();
        if vc.button('Keep it##no') then imgui.CloseCurrentPopup(); end
        imgui.EndPopup();
    end
    if raid.get() == nil then return; end
    send_confirm_popup();

    -- raid checks: everyone, or only who is missing (jobs before the post, confirmations after it)
    if vc.button('Raid check ALL') then ask_send('poll'); end
    tip('Asks everyone to send their jobs: ' .. raid.call_target() .. ' (Roll Call > Send to; you confirm first)');
    imgui.SameLine();
    local missing, what = raid.missing();
    if #missing > 0 then
        if vc.button(('Raid check: Not Received / Not Confirmed (%d)##missing'):format(#missing)) then raid.check_missing(); end
        tip(what == 'jobs'
            and ('Tells the raid check again to alliance members who have not sent their jobs:\n' .. table.concat(missing, ', '))
            or ('Tells their assignment again to everyone who did not receive it or has not confirmed:\n'
                .. table.concat(missing, ', ') .. '\n(Players without the addon cannot confirm: they are resent only when their tell bounced.)'));
    else
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(C.good, (r.posted and 'Everyone has received and confirmed their assignment.')
            or 'Everyone in the alliance has sent their jobs.');
    end

    -- since the post: a box that turns red when the board changed, and Post changes (only those people)
    imgui.SameLine(0, z(16));
    local changes = raid.changes();
    if not r.posted then
        chip('Not posted yet##chg', vc.alpha(C.bad, 0.55));
        tip('Assignments have not gone out for this raid: Post assignments sends the whole board. After that, changes show here.');
    elseif type(rawget(r, 'snap')) ~= 'table' then
        -- posted before changes were tracked: nothing to compare with
        chip('Posted before tracking: post again##chg', vc.alpha(C.bad, 0.55));
        tip('This raid was posted by an older version, so changes since cannot be shown. Post assignments once more and this turns green.');
    elseif #changes == 0 then
        chip('Posted: no changes since##chg', vc.alpha(C.good, 0.30));
        tip('The board is the same as what you posted');
    else
        chip(('Changed since posted: %d##chg'):format(#changes), vc.alpha(C.bad, 0.55));
        local lines = {};
        for _, c in ipairs(changes) do lines[#lines + 1] = c.name .. ': ' .. c.what; end
        tip('Not sent yet:\n' .. table.concat(lines, '\n'));
        imgui.SameLine();
        if vc.button(('Post changes (%d)##postchg'):format(#changes), 'primary') then ask_send('changes'); end
        tip('Tells these people their new assignment (and the party leader tells of the parties that changed), and sends the changed parties to chat again; you confirm first');
    end

    -- main / alt kept apart (placed by hand, or auto-assign found no way to group them)
    local splits = raid.split_groups();
    if #splits > 0 then
        local lines = {};
        for _, g in ipairs(splits) do lines[#lines + 1] = g.where; end
        imgui.SameLine(0, z(10));
        chip(('Main / alt split: %d##split'):format(#splits), vc.alpha(C.gold, 0.45));
        tip('Linked characters in different parties:\n' .. table.concat(lines, '\n')
            .. '\nMove them together by hand, or Auto-assign (it groups them when their jobs fit one party).');
    end

    -- the sections two to a row: Party 1 | Party 2, Party 3 | Outside Heal, Standby | Outside Add
    local gap = z(14);
    local colw = math.floor((vc.avail_w() - gap) / 2);
    local fh = z(26);
    pcall(function() fh = imgui.GetFrameHeightWithSpacing(); end);
    local box_h = z(40) + data.SLOTS * fh;
    local function box(b)
        imgui.PushStyleColor(ImGuiCol_ChildBg, { 0, 0, 0, 0 });
        local open = imgui.BeginChild('##pbox' .. b[1] .. '_' .. b[2], { colw, box_h }, false,
            bit.bor(ImGuiWindowFlags_NoScrollbar or 0, ImGuiWindowFlags_NoScrollWithMouse or 0));
        if open then
            if not vc.has_fonts() then pcall(imgui.SetWindowFontScale, vc.scale()); end
            vc.safe(draw_party, r, b[1], ally, b[2], b[2] + data.SLOTS - 1);
        end
        imgui.EndChild();
        imgui.PopStyleColor(1);
    end
    for _, row in ipairs({ { { 1, 1 }, { 2, 1 } }, { { 3, 1 }, { data.OH, 1 } }, { { data.SB, 1 }, { data.OA, 1 } } }) do
        box(row[1]);
        if row[2] then imgui.SameLine(0, gap); box(row[2]); end
    end

    local un = raid.unassigned();
    vc.section('UNASSIGNED ROLE', ('%d registered without a slot'):format(#un));
    if #un == 0 then imgui.TextColored(C.mute, 'Everyone registered has a party, outside heal, outside add or standby slot.'); end
    for i, name in ipairs(un) do
        local m = r.roster[name];
        local x0 = imgui.GetCursorPosX();
        imgui.TextColored(C.mute, ('%2d'):format(i));
        imgui.SameLine(x0 + z(24));
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(C.text, name);
        imgui.SameLine(x0 + z(130));
        local full = data.signup_pretty(m.jobs, m.subs, m.gear);
        imgui.TextColored(C.dim, vc.fit_text(full, z(300)));
        tip(full);
        imgui.SameLine(x0 + z(440));
        if vc.button('To standby##un' .. i) then
            if not raid.to_standby(name) then raid.warn('Standby is full: clear a standby slot first.'); end
        end
        tip('Puts ' .. name .. ' in the first open standby slot');
        imgui.SameLine();
        if vc.button('Sit out##uo' .. i) then raid.set_out(name, true); end
        tip('Leaves them off the board (they stay registered: bring them back on Roll Call)');
    end
    vc.note('Put someone in a party or outside heal from that slot\'s member list, or on standby with To standby. Unassigned is posted too.');
    vc.note('The small box before a slot number makes that member the party leader: Post assignments then tells them who to invite, and tells the rest of the party who will invite them.');

end

local buf_saved_find = { '' };
local SRC_LABEL = { addon = 'addon', tell = 'by tell', manual = 'by hand', self = 'you', saved = 'from saved' };
local SEL_OVERLAP = ImGuiSelectableFlags_AllowOverlap or ImGuiSelectableFlags_AllowItemOverlap or 16;

local function add_by_hand()
    imgui.TextColored(C.dim, 'Add by hand:');
    imgui.SameLine(); input('##addn', buf_add_name, 120, 'Name');
    imgui.SameLine(); input('##addj', buf_add_jobs, 240, 'WHM.B/SCH/RDM BLM/WHM');
    imgui.SameLine();
    if vc.button('Add') then
        local jobs, subs, gear = data.parse_signup(buf_add_jobs[1]);
        if raid.get() == nil then
            raid.warn('Start a raid first (Raid Board).');
        elseif raid.cap(buf_add_name[1]) ~= '' and #jobs > 0 then
            raid.register(buf_add_name[1], jobs, 'manual', false, subs, gear);
            buf_add_name[1], buf_add_jobs[1] = '', '';
        else
            raid.warn('Give a name and at least one job.');
        end
    end
    tip('Adds them to this raid (and to the saved sign-ups)');
    -- how to type the jobs (the same format as the !rr tell, from Help)
    imgui.Dummy({ 1, z(2) });
    vc.note('Type each job as JOB.GEAR/SUB/SUB, best job first, with a space between jobs. For example:');
    pcall(imgui.Indent, z(20));
    imgui.TextColored(C.gold, 'WHM.B/SCH/RDM BLM.G/WHM/SCH COR.T/WHM/NIN');
    vc.stat('  WHM.B/SCH/RDM', '1st choice WHM, BIS gear, can sub SCH or RDM', C.text, 170);
    vc.stat('  BLM.G/WHM/SCH', '2nd choice BLM, GOOD gear, can sub WHM or SCH', C.text, 170);
    vc.stat('  COR.T/WHM/NIN', '3rd choice COR, TEMU gear, can sub WHM or NIN', C.text, 170);
    pcall(imgui.Unindent, z(20));
    vc.note('.B = BIS, .G = GOOD, .T = TEMU (leave it off if unsure). Up to 5 subjobs per job. Just jobs is fine too:  WHM BLM COR');
end

--- Every sign-up ever received, newest first: Add to raid (up) or Forget. A new sign-up from someone
--- replaces their old one and moves them to the top (shown as NEW for a few minutes).
local function saved_section(r)
    local saved = raid.saved();
    local find = (buf_saved_find[1] or ''):lower();
    local names, total, in_raid = {}, 0, 0;
    for name, e in pairs(saved) do
        total = total + 1;
        if r and r.roster[name] then in_raid = in_raid + 1; end
        local text = (name .. ' ' .. table.concat(e.jobs or {}, ' ')):lower();
        if find == '' or text:find(find, 1, true) then names[#names + 1] = name; end
    end
    table.sort(names, function (a, b)
        local ta, tb = tonumber(saved[a].t) or 0, tonumber(saved[b].t) or 0;
        if ta ~= tb then return ta > tb; end
        return a < b;
    end);
    vc.section('SAVED SIGN-UPS', ('%d saved  -  %d in this raid  -  newest first, refreshed by each new sign-up'):format(total, in_raid));
    vc.search_box('##savedfind', buf_saved_find, 'Search name or job', 240);
    local x0 = imgui.GetCursorPosX();
    local COLS = { 0, 110, 420, 520, 590 };
    imgui.TextColored(C.mute, 'Name');
    imgui.SameLine(x0 + z(COLS[2])); imgui.TextColored(C.mute, 'Jobs (best first) / subjobs');
    imgui.SameLine(x0 + z(COLS[3])); imgui.TextColored(C.mute, 'Last sign-up');
    fixed_list('##saved', 210, function ()
        local lx = imgui.GetCursorPosX();
        for i, name in ipairs(names) do
            local e = saved[name];
            local here = r and r.roster[name];
            local fresh = os.time() - (tonumber(e.t) or 0) < 300;   -- signed up in the last 5 minutes
            imgui.SetCursorPosX(lx + z(6));
            pcall(imgui.AlignTextToFramePadding);
            imgui.TextColored(fresh and C.good or C.text, name);
            imgui.SameLine(lx + z(COLS[2]));
            local full = data.signup_pretty(e.jobs, e.subs, e.gear);
            imgui.TextColored(C.dim, vc.fit_text(full, z(300)));
            tip(full);
            imgui.SameLine(lx + z(COLS[3]));
            local when = (os.date('%Y', e.t or 0) == os.date('%Y')) and os.date('%b %d', e.t or 0) or os.date('%b %d %Y', e.t or 0);
            imgui.TextColored(fresh and C.good or C.mute, fresh and ('NEW ' .. when) or when);
            tip(('Last sign-up %s  (%s)%s%s'):format(os.date('%Y-%m-%d %H:%M', e.t or 0), SRC_LABEL[e.src] or e.src or '?',
                e.ver and ('  -  addon ' .. e.ver) or '',
                (tonumber(rawget(e, 'count')) or 1) > 1 and ('\n%d sign-ups since %s'):format(rawget(e, 'count'), os.date('%Y-%m-%d', tonumber(rawget(e, 'first')) or tonumber(rawget(e, 't')) or 0)) or ''));
            imgui.SameLine(lx + z(COLS[4]));
            if here then
                imgui.TextColored(C.good, 'in this raid');
                tip(name .. ' is in this raid with this sign-up');
            elseif r then
                if arrow_button('up' .. i, 'Add to raid', true, 104) then raid.move_up(name); end
                tip('Brings ' .. name .. ' into this raid with this sign-up');
            else
                imgui.TextColored(C.mute, 'no raid running');
            end
            imgui.SameLine();
            if vc.button('Forget##fg' .. i) then raid.forget(name); end
            tip('Deletes this saved sign-up');
            imgui.Dummy({ 1, z(2) });
        end
        if #names == 0 then
            imgui.TextColored(C.mute, total == 0 and '  Nothing saved yet: sign-ups you get are kept here.' or '  Nothing matches the search.');
        end
    end, true);
end

--------------------------------------------------------------------------------
-- Tell Lists (under Roll Call): saved lists of names, each checked or not for the raid check
--------------------------------------------------------------------------------
local buf_tl_add, buf_tl_title, buf_tl_find = { '' }, { '' }, { '' };
local tl_msg = nil;

--- A small check box, centred on a frame-height row. Returns clicked, and the row's y (to put the
--- next item back on it after SameLine).
local function check_box(id, on)
    local bs = z(14);
    local y0 = imgui.GetCursorPosY();
    local fh = bs;
    pcall(function() fh = imgui.GetFrameHeight(); end);
    pcall(imgui.SetCursorPosY, y0 + math.max(0, (fh - bs) / 2));
    local bx, by = vc.screen_pos();
    local clicked = imgui.InvisibleButton('##cb' .. id, { bs, bs });
    local hov = imgui.IsItemHovered();
    pcall(function()
        local dl = imgui.GetWindowDrawList();
        if on then dl:AddRectFilled({ bx, by }, { bx + bs, by + bs }, vc.u32(C.acc), z(3)); end
        dl:AddRect({ bx, by }, { bx + bs, by + bs }, vc.u32((on or hov) and C.acc or C.dim), z(3), 0, 1.2);
        if on then
            local e = bs / 4;
            local col = vc.u32(C.bg);
            dl:AddLine({ bx + e * 0.9, by + bs / 2 }, { bx + e * 1.8, by + bs / 2 + e }, col, 1.8);
            dl:AddLine({ bx + e * 1.8, by + bs / 2 + e }, { bx + e * 3.2, by + e * 1.1 }, col, 1.8);
        end
    end);
    return clicked, y0;
end

--- The saved lists, to pick the one in use (open with imgui.OpenPopup('##tl_pick')).
local function tell_pick_popup()
    if imgui.BeginPopup('##tl_pick') then
        local _, cur = raid.tell_cur();
        for i, l in ipairs(raid.tell_lists()) do
            local n = 0;
            for _, p in ipairs(l.people) do if p.on == true then n = n + 1; end end
            if imgui.Selectable(('%s   (%d of %d checked)##tlp%d'):format(l.title, n, #l.people, i), i == cur) then raid.tell_use(i); end
        end
        imgui.EndPopup();
    end
end

local function page_tells()
    vc.title('Tell Lists', 'who the raid check is told to: check names, and save lists');
    local l = raid.tell_cur();
    local on, all = raid.tell_counts();

    -- the list in use, and saving lists
    vc.section('LIST', ('%d saved'):format(#raid.tell_lists()));
    pcall(imgui.AlignTextToFramePadding);
    imgui.TextColored(C.dim, 'Using');
    imgui.SameLine();
    if vc.button(l.title .. '  v##tlpick2') then imgui.OpenPopup('##tl_pick'); end
    tip('Pick a saved list: the raid check tells the checked names on it');
    tell_pick_popup();
    imgui.SameLine();
    pcall(imgui.AlignTextToFramePadding);
    imgui.TextColored(on > 0 and C.good or C.bad, ('%d of %d checked'):format(on, all));
    if raid.call_set().tells then
        imgui.SameLine(0, z(16));
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(C.mute, 'The raid check tells the checked names.');
    else
        imgui.SameLine(0, z(16));
        if vc.button('Send raid checks to this list##tlon') then raid.toggle_call('tells'); end
        tip('Turns on Roll Call > Send to: Tell list (it is off, so the raid check tells no one yet)');
    end

    local function done(err)
        tl_msg = err;
        if err == nil then buf_tl_title[1] = ''; end
    end
    input('##tltitle', buf_tl_title, 160, 'List name');
    imgui.SameLine();
    if vc.button('New list##tlnew') then done(raid.tell_new(buf_tl_title[1], false)); end
    tip('Starts a new, empty list with this name');
    imgui.SameLine();
    if vc.button('Save as copy##tlcopy') then done(raid.tell_new(buf_tl_title[1], true)); end
    tip('Saves ' .. l.title .. ', check marks and all, as a new list with this name');
    imgui.SameLine();
    if vc.button('Rename##tlren') then done(raid.tell_rename(buf_tl_title[1])); end
    tip('Renames ' .. l.title .. ' to this name');
    imgui.SameLine();
    if vc.button('Delete list##tldel', 'danger') then imgui.OpenPopup('##tl_del'); end
    tip('Deletes ' .. l.title);
    if imgui.BeginPopup('##tl_del') then
        imgui.Text(('Delete the list %s (%d names)?'):format(l.title, all));
        if vc.button('Delete it', 'danger') then raid.tell_delete(); imgui.CloseCurrentPopup(); end
        imgui.SameLine();
        if vc.button('Keep it') then imgui.CloseCurrentPopup(); end
        imgui.EndPopup();
    end
    if tl_msg then imgui.TextColored(C.bad, tl_msg); end

    -- adding names
    vc.section('NAMES', ('%d of %d checked'):format(on, all));
    input('##tladd', buf_tl_add, 240, 'Names: one, or several with spaces');
    imgui.SameLine();
    if vc.button('Add##tladd') then
        local names = {};
        for n in (buf_tl_add[1] or ''):gmatch('%a+') do names[#names + 1] = n; end
        raid.say(('Tell list %s: added %d.'):format(l.title, raid.tell_list_add(names)));
        buf_tl_add[1] = '';
    end
    tip('Adds these names, checked');
    imgui.SameLine();
    if vc.button('+ Alliance##tlally') then
        local names = {};
        for name in pairs(raid.alliance()) do names[#names + 1] = name; end
        raid.say(('Tell list %s: added %d from your party / alliance.'):format(l.title, raid.tell_list_add(names)));
    end
    tip('Adds everyone in your party and alliance');
    imgui.SameLine();
    if vc.button('+ Saved sign-ups##tlsaved') then
        local names = {};
        for name in pairs(raid.saved()) do names[#names + 1] = name; end
        raid.say(('Tell list %s: added %d from Saved sign-ups.'):format(l.title, raid.tell_list_add(names)));
    end
    tip('Adds everyone who has ever sent you their jobs');

    -- search, and check / uncheck many at once (only the names shown, when searching)
    imgui.Dummy({ 1, z(2) });
    vc.search_box('##tlfind', buf_tl_find, 'Search names', 180);
    local find = (buf_tl_find[1] or ''):lower();
    local shown, nshown = {}, 0;
    for _, p in ipairs(l.people) do
        if find == '' or p.who:lower():find(find, 1, true) then shown[p.who] = true; nshown = nshown + 1; end
    end
    local only = (find ~= '') and shown or nil;
    imgui.SameLine();
    if vc.button((only and 'Check these' or 'Check all') .. '##tlall') then raid.tell_check_all(true, only); end
    tip(only and 'Checks the names shown' or 'Checks every name: all get the raid check');
    imgui.SameLine();
    if vc.button((only and 'Uncheck these' or 'Uncheck all') .. '##tlnone') then raid.tell_check_all(false, only); end
    tip(only and 'Unchecks the names shown' or 'Unchecks every name (then check just the ones you want)');
    imgui.SameLine();
    if vc.button('Check alliance##tlcally') then
        local ally = raid.alliance();
        raid.tell_check_all(false);
        raid.tell_check_all(true, ally);
    end
    tip('Checks only the names in your party / alliance now');
    imgui.SameLine();
    if vc.button('Remove unchecked##tldrop') then
        raid.say(('Tell list %s: took off %d unchecked.'):format(l.title, raid.tell_drop_unchecked()));
    end
    tip('Takes every unchecked name off this list');
    if all > 0 then
        imgui.SameLine();
        if vc.button('Clear##tlclear', 'danger') then imgui.OpenPopup('##tl_clear'); end
        tip('Takes every name off this list');
        if imgui.BeginPopup('##tl_clear') then
            imgui.Text(('Take all %d names off %s?'):format(all, l.title));
            if vc.button('Clear it', 'danger') then raid.tell_list_clear(); imgui.CloseCurrentPopup(); end
            imgui.SameLine();
            if vc.button('Keep it') then imgui.CloseCurrentPopup(); end
            imgui.EndPopup();
        end
    end

    -- the names: check box, name, where they are, take off
    imgui.Dummy({ 1, z(4) });
    local x0 = imgui.GetCursorPosX();
    local COLS = { 6, 30, 170, 420 };
    imgui.SetCursorPosX(x0 + z(COLS[2])); imgui.TextColored(C.mute, 'Name');
    imgui.SameLine(x0 + z(COLS[3])); imgui.TextColored(C.mute, 'Now');
    local r = raid.get();
    local ally, saved = raid.alliance(), raid.saved();
    local drop = nil;
    fixed_list('##tlnames', 320, function ()
        local lx = imgui.GetCursorPosX();
        if all == 0 then
            imgui.TextColored(C.mute, '  Empty: type names above, or add your alliance or your saved sign-ups.');
            return;
        end
        if nshown == 0 then imgui.TextColored(C.mute, '  No name matches the search.'); return; end
        for i, p in ipairs(l.people) do
            if shown[p.who] then
                local checked = p.on == true;
                imgui.SetCursorPosX(lx + z(COLS[1]));
                local clicked, y0 = check_box('tl' .. i, checked);
                if clicked then raid.tell_check(p.who, not checked); end
                tip(checked and (p.who .. ' gets the raid check. Click to leave them out.') or (p.who .. ' is left out. Click to send them the raid check.'));
                imgui.SameLine(lx + z(COLS[2]));
                pcall(imgui.SetCursorPosY, y0);
                pcall(imgui.AlignTextToFramePadding);
                imgui.TextColored(checked and C.text or C.mute, p.who);
                imgui.SameLine(lx + z(COLS[3]));
                local sv = saved[p.who];
                if r and r.roster[p.who] then
                    imgui.TextColored(C.good, 'in this raid');
                elseif ally[p.who] then
                    imgui.TextColored(C.acc, 'in your alliance');
                elseif sv then
                    imgui.TextColored(C.mute, 'signed up ' .. os.date('%b %d', tonumber(rawget(sv, 't')) or 0));
                else
                    imgui.TextColored(C.mute, '-');
                end
                imgui.SameLine(lx + z(COLS[4]));
                if vc.button('x##tlx' .. i) then drop = p.who; end
                tip('Take ' .. p.who .. ' off this list');
            end
        end
    end, true);
    if drop then raid.tell_list_remove(drop); end
    vc.note('Only checked names get the raid check (Roll Call > Raid check, with Send to: Tell list on). Lists and check marks are saved per character.');
end

local function page_roll()
    local r = raid.get();
    vc.title('Roll Call', 'who is in this raid, and who you have heard from before');
    if r == nil then
        start_picker();
        saved_section(nil);
        return;
    end
    raid.save_roster();
    local roll = raid.roll();
    local saved = raid.saved();
    local nreg, nally, missing = 0, 0, 0;
    for _, e in ipairs(roll) do
        if e.reg then nreg = nreg + 1; end
        if e.ally then nally = nally + 1; if not e.reg then missing = missing + 1; end end
    end
    imgui.TextColored(C.dim, ('%d registered  -  %d in alliance  -  '):format(nreg, nally));
    imgui.SameLine(0, 0);
    imgui.TextColored(missing > 0 and C.bad or C.good, ('%d in alliance not registered'):format(missing));
    local older = 0;
    for _, e in ipairs(roll) do
        if e.reg and e.reg.addon and e.reg.ver and not data.ver_at_least(e.reg.ver, data.VERSION) then older = older + 1; end
    end
    if older > 0 then
        imgui.SameLine(0, 0);
        imgui.TextColored(C.gold, ('  -  %d on an older Raid Roles'):format(older));
        tip('They can still sign up, get assignments and confirm. Hover their Registered column for the version.');
    end

    local cfg = store.me.cfg;
    if vc.button('Roll call##rollcheck', 'primary') then ask_send('poll'); end
    tip('Sends the raid check to ' .. raid.call_target() .. ' (you confirm first)');
    send_confirm_popup();
    imgui.SameLine();
    if vc.button(('Nudge %d unregistered'):format(missing)) then raid.nudge(); end
    tip('Sends each alliance member who has not registered a tell with how to sign up');

    -- where the raid check goes: any of the channels and the tell list (click to turn each on or off)
    imgui.SameLine(0, z(24));
    pcall(imgui.AlignTextToFramePadding);
    imgui.TextColored(C.dim, 'Send to');
    imgui.SameLine();
    chan_toggles('callto', CALL_OPTS, raid.call_set(), raid.toggle_call, 'raid check');

    if cfg.call_tells then
        local l = raid.tell_cur();
        local on, all = raid.tell_counts();
        imgui.Dummy({ 1, z(2) });
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(C.dim, 'Tell list');
        imgui.SameLine();
        if vc.button(l.title .. '  v##tlpick') then imgui.OpenPopup('##tl_pick'); end
        tip('Pick which saved list the raid check tells');
        tell_pick_popup();
        imgui.SameLine();
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(on > 0 and C.text or C.bad, ('%d of %d checked'):format(on, all));
        imgui.SameLine();
        if vc.button('+ Tell list##tlmanage') then win.page = 'tells'; end
        tip('Open Tell Lists: add names, check who gets the raid check, and save lists');
        imgui.Dummy({ 1, z(2) });
    end

    -- top: this raid (the alliance and everyone registered)
    vc.section('IN THIS RAID', ('%d'):format(#roll));
    local x0 = imgui.GetCursorPosX();
    local COLS = { 0, 110, 420, 510, 590 };
    imgui.TextColored(C.mute, 'Name');
    imgui.SameLine(x0 + z(COLS[2])); imgui.TextColored(C.mute, 'Jobs (best first) / subjobs');
    imgui.SameLine(x0 + z(COLS[3])); imgui.TextColored(C.mute, 'Registered');
    imgui.SameLine(x0 + z(COLS[4])); imgui.TextColored(C.mute, 'In alliance');

    fixed_list('##roll', 230, function ()
        local lx = imgui.GetCursorPosX();
        for i, e in ipairs(roll) do
            local name = e.name;
            local y = imgui.GetCursorPosY();
            if imgui.Selectable('##rc' .. name, sel_roll == name, SEL_OVERLAP, { 0, z(26) }) then sel_roll = name; end
            imgui.SetCursorPosY(y);
            imgui.SetCursorPosX(lx + z(6));
            pcall(imgui.AlignTextToFramePadding);
            local out = e.reg and e.reg.out;
            imgui.TextColored(out and C.mute or C.text, name);
            local linked = e.reg and raid.linked_with(name);
            if linked then
                imgui.SameLine(0, z(4));
                imgui.TextColored(C.teal, '&');
                tip(('%s is linked with %s: auto-assign keeps them in the same party'):format(name, table.concat(linked, ', ')));
            end
            imgui.SameLine(lx + z(COLS[2]));
            local full = e.reg and data.signup_pretty(e.reg.jobs, e.reg.subs, e.reg.gear) or '-';
            imgui.TextColored(C.dim, vc.fit_text(full, z(300)));
            if e.reg then tip(full); end
            imgui.SameLine(lx + z(COLS[3]));
            if e.reg then
                local older = e.reg.addon and e.reg.ver and not data.ver_at_least(e.reg.ver, data.VERSION);
                local label = out and 'sitting out' or (SRC_LABEL[e.reg.src] or e.reg.src);
                if not out and e.reg.addon and e.reg.ver then label = label .. ' ' .. e.reg.ver; end
                imgui.TextColored(out and C.mute or (older and C.gold or C.good), label);
                if older then
                    tip(('%s runs Raid Roles %s (you have %s). It still works together; they can update when convenient.')
                        :format(name, e.reg.ver, data.VERSION));
                end
            else
                imgui.TextColored(C.bad, 'NOT registered');
            end
            imgui.SameLine(lx + z(COLS[4]));
            if e.ally then imgui.TextColored(C.text, ('%s  pt %d'):format(e.ally.job or '?', e.ally.block));
            else imgui.TextColored(C.mute, 'no'); end
            imgui.SameLine(lx + z(COLS[5]));
            if e.reg and e.reg.src ~= 'self' then
                if arrow_button('dn' .. i, 'Move down', false, 104) then raid.move_down(name); if sel_roll == name then sel_roll = nil; end end
                tip('Takes ' .. name .. ' out of this raid (and its slots). Their sign-up stays in Saved sign-ups.');
            elseif not e.reg and saved[name] then
                if arrow_button('us' .. i, 'Use saved', true, 104) then raid.move_up(name); end
                tip('Signs ' .. name .. ' up with their saved jobs: ' .. data.signup_pretty(saved[name].jobs, saved[name].subs, saved[name].gear));
            end
            imgui.SetCursorPosY(y + z(26));
        end
        if #roll == 0 then imgui.TextColored(C.mute, '  Nobody yet: run a raid check, or add people from Saved sign-ups.'); end
    end, true);

    -- the picked member
    if sel_roll and r.roster[sel_roll] then
        local m = r.roster[sel_roll];
        imgui.TextColored(C.acc, sel_roll);
        imgui.SameLine();
        if vc.button(m.out and 'Bring back' or 'Sit out') then raid.set_out(sel_roll, not m.out); end
        tip('Sitting out keeps them in the raid but off the board');
        imgui.SameLine();
        if vc.button('Tell assignment') then if not raid.tell_assignment(sel_roll) then raid.warn(sel_roll .. ' has no slot.'); end end
        -- main / alt: the member sets it on My Jobs; the leader can set it here too (players without the addon)
        imgui.SameLine(0, z(16));
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(C.dim, 'Same party as');
        imgui.SameLine();
        if roll_pair_for ~= sel_roll then roll_pair_for = sel_roll; roll_pair[1] = rawget(m, 'pair') or ''; end
        input('##rollpair', roll_pair, 120, 'main / alt');
        tip('Their other character (main or alt): auto-assign keeps the two in one party. Empty + Set unlinks them.');
        imgui.SameLine();
        if vc.button('Set##rollpairset') then raid.set_pair(sel_roll, roll_pair[1]); end
    elseif sel_roll then
        imgui.TextColored(C.acc, sel_roll);
        imgui.SameLine();
        if vc.button('Nudge') then raid.nudge({ sel_roll }); end
        imgui.SameLine();
        imgui.TextColored(C.dim, 'or add their jobs below');
        if buf_add_name[1] == '' then buf_add_name[1] = sel_roll; end
    end
    add_by_hand();

    -- bottom: everyone heard from before
    saved_section(r);
end

--------------------------------------------------------------------------------
-- Zerg (leader): 3 bards and 3 corsairs, two songs / two rolls each, rotating P1 > P2 > P3
--------------------------------------------------------------------------------
local buf_zname = { '' };

--- A drop-down list (songs, rolls). Returns the picked entry or nil.
local function pick_list(id, list, cur, w)
    local picked = nil;
    pcall(imgui.PushItemWidth, z(w));
    if imgui.BeginCombo('##' .. id, cur or '') then
        for _, item in ipairs(list) do
            if imgui.Selectable(item .. '##' .. id .. item, item == cur) then picked = item; end
        end
        imgui.EndCombo();
    end
    pcall(imgui.PopItemWidth);
    return picked;
end

--- Who plays a zerg part: people signed up with that job first, then anyone, or a typed name. '' clears.
local function zerg_name_picker(id, cur, job, w)
    local r = raid.get();
    local picked = nil;
    imgui.PushStyleColor(ImGuiCol_Text, cur ~= '' and C.text or C.mute);
    if imgui.Button((cur ~= '' and cur or '(pick)') .. '##zn' .. id, { z(w), 0 }) then
        buf_zname[1] = '';
        imgui.OpenPopup('znp' .. id);
    end
    imgui.PopStyleColor(1);
    tip('Who plays this part');
    if imgui.BeginPopup('znp' .. id) then
        local fit, other = {}, {};
        for name, m in pairs(r and r.roster or {}) do
            local has = false;
            for _, j in ipairs(m.jobs or {}) do if j == job then has = true; end end
            if has then fit[#fit + 1] = name; else other[#other + 1] = name; end
        end
        table.sort(fit); table.sort(other);
        imgui.TextColored(C.teal, ('Signed up with %s'):format(job));
        if #fit == 0 then imgui.TextColored(C.mute, '  nobody'); end
        for _, name in ipairs(fit) do
            local m = r.roster[name];
            local g = data.gear_label(data.gear_of(m, job));
            local subs = data.subs_of(m, job);
            if imgui.Selectable(('%s  -  %s%s%s##zf%s'):format(name, job, g ~= '' and (' ' .. g) or '',
                    #subs > 0 and ('  /' .. table.concat(subs, '/')) or '', id), cur == name) then picked = name; end
        end
        if #other > 0 then
            imgui.Separator();
            imgui.TextColored(C.mute, 'Others signed up');
            for _, name in ipairs(other) do
                if imgui.Selectable(name .. '##zo' .. id, cur == name) then picked = name; end
            end
        end
        imgui.Separator();
        imgui.TextColored(C.mute, 'Or type a name');
        input('##zt' .. id, buf_zname, 140, 'Name');
        imgui.SameLine();
        if vc.button('Set##zs' .. id) and raid.cap(buf_zname[1]) ~= '' then
            picked = raid.cap(buf_zname[1]);
            imgui.CloseCurrentPopup();
        end
        if imgui.Selectable('Clear##zc' .. id) then picked = ''; end
        imgui.EndPopup();
    end
    return picked;
end

local END_OPTS = { { true, 'Stay in P3' }, { false, 'Leave' } };

local function zerg_rows(kind, zg)
    local list = (kind == 'brd') and zg.brd or zg.cor;
    local job = (kind == 'brd') and 'BRD' or 'COR';
    local items = (kind == 'brd') and data.SONGS or data.ROLLS;
    for i, e in ipairs(list) do
        local id = kind .. i;
        local x0 = imgui.GetCursorPosX();
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(C.gold, ('%s %d'):format(job, i));
        imgui.SameLine(x0 + z(54));
        local nn = zerg_name_picker(id, e.name, job, 118);
        if nn ~= nil then e.name = nn; store.save(); end
        imgui.SameLine(x0 + z(180));
        local a = pick_list(id .. 'a', items, e.a, 170);
        if a then e.a = a; store.save(); end
        imgui.SameLine();
        local b = pick_list(id .. 'b', items, e.b, 170);
        if b then e.b = b; store.save(); end
        imgui.SameLine();
        local v = vc.seg('end' .. id, END_OPTS, e.stay);
        if v ~= nil then e.stay = v; store.save(); end
        tip('After party 3: stay in that party, or leave the alliance');
        imgui.SameLine();
        if vc.button('Tell##zt' .. id) then
            if not raid.zerg_tell(kind == 'brd' and 'B' or 'C', i) then raid.warn('Pick who plays it first (and not yourself).'); end
        end
        tip('Tells ' .. (e.name ~= '' and e.name or 'them') .. ' their part');
    end
end

local function team_text(zg, t)
    local b, c = zg.brd[t], zg.cor[t];
    return ('%s / %s'):format(b.name ~= '' and b.name or 'BRD ' .. t, c.name ~= '' and c.name or 'COR ' .. t);
end

local function page_zerg()
    vc.title('Zerg', 'bards and corsairs rotate through the parties');
    local r = raid.get();
    if r == nil then
        vc.note('Start a raid first (Raid Board), then plan the zerg here.');
        start_picker();
        return;
    end
    local zg = raid.zerg();
    if vc.button('Post zerg plan', 'primary') then raid.zerg_post(); end
    tip('Posts the plan to ' .. raid.CHANNEL_NAME[store.me.cfg.channel or 'p'] .. ' (the first channel picked for Post assignments) and tells each bard and corsair their part');
    imgui.SameLine();
    if vc.button('Reset songs and rolls') then raid.zerg_reset(); end
    tip('Back to Minuet x2, Madrigal x2, March x2 and the default rolls (names are kept)');
    vc.note('Bard n and corsair n are team n. Every team starts in party 1, does its 2 songs / 2 rolls, drops, '
        .. 'joins party 2, then party 3, and then stays or leaves. Party leaders keep 2 spots open and invite team 1, then 2, then 3.');

    vc.section('BARDS', '2 songs each');
    zerg_rows('brd', zg);
    vc.section('CORSAIRS', '2 rolls each');
    zerg_rows('cor', zg);

    -- the rotation: step s, team t is in party s - t + 1
    vc.section('ROTATION', 'a team moves on once it has sung / rolled');
    local x0 = imgui.GetCursorPosX();
    local CW = 220;
    imgui.TextColored(C.mute, 'Step');
    for p = 1, data.MAX_PARTIES do imgui.SameLine(x0 + z(60 + (p - 1) * CW)); imgui.TextColored(C.mute, 'Party ' .. p); end
    for s = 1, data.ZERG_STEPS do
        imgui.TextColored(C.dim, tostring(s));
        for p = 1, data.MAX_PARTIES do
            local t = s - p + 1;
            imgui.SameLine(x0 + z(60 + (p - 1) * CW));
            if t >= 1 and t <= data.ZERG_TEAMS then
                imgui.TextColored(C.text, vc.fit_text(('Team %d: %s'):format(t, team_text(zg, t)), z(CW - 12)));
            else
                imgui.TextColored(C.mute, '-');
            end
        end
    end

    vc.section('PARTY LEADERS', 'invite in this order');
    for p = 1, data.MAX_PARTIES do
        imgui.TextColored(C.teal, ('Party %d'):format(p));
        for t = 1, data.ZERG_TEAMS do
            imgui.SameLine();
            imgui.TextColored(t == 1 and C.text or C.dim, ('  %d) Team %d  (%s)'):format(t, t, team_text(zg, t)));
        end
    end
    vc.note('Invite the next team when the one before it drops. Every party ends up with all 6 songs and all 6 rolls.');
    local stays, leaves = {}, {};
    for _, k in ipairs({ 'brd', 'cor' }) do
        for _, e in ipairs(zg[k]) do
            if e.name ~= '' then if e.stay then stays[#stays + 1] = e.name; else leaves[#leaves + 1] = e.name; end end
        end
    end
    if #stays + #leaves > 0 then
        imgui.TextColored(C.dim, ('After party 3:  stay: %s   -   leave: %s'):format(
            #stays > 0 and table.concat(stays, ', ') or 'nobody', #leaves > 0 and table.concat(leaves, ', ') or 'nobody'));
    end
end

--- The zerg part of My Assignment (a member's own part, and the whole plan).
zerg_card = function ()
    local zm = store.me.zerg_mine;
    if zm == nil or #(zm.list or {}) == 0 then return; end
    vc.section('ZERG', 'from ' .. (zm.leader or '?'));
    local e = zm.me;
    if e then
        big(('%s %d  -  %s + %s'):format(e.role, e.n, e.a, e.b), C.gold, 24);
        vc.note(('Start in party 1. %s, then drop and join party 2, then party 3. After party 3: %s.'):format(
            e.role == 'BRD' and 'Sing your 2 songs' or 'Do your 2 rolls', e.stay and 'stay in that party' or 'leave the alliance'));
        local cur = raid.my_job();
        if cur == e.role then imgui.TextColored(C.good, 'You are on ' .. cur .. '.');
        else imgui.TextColored(C.bad, ('You are on %s: change to %s.'):format(cur or '?', e.role)); end
    end
    local by = {};
    for _, x in ipairs(zm.list) do by[x.role .. x.n] = x; end
    for t = 1, data.ZERG_TEAMS do
        local b, c = by['BRD' .. t], by['COR' .. t];
        imgui.TextColored(C.teal, ('Team %d'):format(t));
        imgui.SameLine(z(70));
        local me = raid.my_name();
        imgui.TextColored((b and b.name == me) and C.acc or C.text,
            b and ('BRD %s: %s + %s'):format(b.name, b.a, b.b) or 'BRD -');
        imgui.SameLine(z(420));
        imgui.TextColored((c and c.name == me) and C.acc or C.text,
            c and ('COR %s: %s + %s'):format(c.name, c.a, c.b) or 'COR -');
    end
    imgui.Dummy({ 1, z(6) });
end

local function page_fights()
    vc.title('Fights', 'saved compositions');
    local fights = store.fights;
    if sel_fight > #fights then sel_fight = #fights; end

    vc.section('SAVED FIGHTS', ('%d'):format(#fights));
    fixed_list('##fights', 200, function ()
        if #fights == 0 then imgui.TextColored(C.mute, '  No fights saved: click New.'); end
        for i, f in ipairs(fights) do
            local np = #(f.parties or {});
            if vc.row('##fr' .. i, { no_icon = true, name = f.name, selected = sel_fight == i,
                    right = ('%s%d part%s'):format(f.fav == true and 'Favorite  -  ' or '', np, np == 1 and 'y' or 'ies') }) then
                sel_fight = i;
            end
        end
    end);

    local f = fights[sel_fight];
    if f == nil then
        if vc.button('New fight') then
            fights[#fights + 1] = { name = 'New fight', notes = '', parties = { { label = 'Party 1', slots = { '', '', '', '', '', '' } } } };
            sel_fight = #fights; store.save_fights();
        end
        return;
    end

    local r = raid.get();
    if vc.button(r and 'Use on the board' or 'Start a raid with it', 'primary') then
        if r then raid.use_fight(f); else raid.start(f, false); end
        win.page = 'board';
    end
    tip('Puts this composition on the Raid Board (registrations are kept)');
    imgui.SameLine();
    if r and vc.button('Save board as this fight') then
        f.parties = {};
        for p = 1, data.MAX_PARTIES do local party = r.comp[p]; f.parties[p] = { label = party.label, slots = store.copy(party.slots) }; end
        f.standby = { slots = store.copy(r.comp[data.SB].slots) };
        f.outside = { slots = store.copy(r.comp[data.OH].slots) };
        f.outside_add = { slots = store.copy(r.comp[data.OA].slots) };
        if (r.notes or '') ~= '' and (f.notes or '') == '' then f.notes = r.notes; end
        store.save_fights();
        raid.say('Saved the board over ' .. f.name .. '.');
    end
    imgui.SameLine();
    if vc.button('New') then
        local src = r and r.comp or nil;
        local nf = { name = 'New fight', parties = {}, notes = '' };
        if src then
            for p = 1, data.MAX_PARTIES do local party = src[p]; nf.parties[p] = { label = party.label, slots = store.copy(party.slots) }; end
            nf.standby = { slots = store.copy(src[data.SB].slots) };
            nf.outside = { slots = store.copy(src[data.OH].slots) };
            nf.outside_add = { slots = store.copy(src[data.OA].slots) };
        else nf.parties[1] = { label = 'Party 1', slots = { '', '', '', '', '', '' } }; end
        fights[#fights + 1] = nf;
        sel_fight = #fights; store.save_fights();
    end
    tip('A new fight (a copy of the board, if a raid is running)');
    imgui.SameLine();
    if vc.button('Delete', 'danger') then
        table.remove(fights, sel_fight);
        sel_fight = math.max(1, sel_fight - 1);
        store.save_fights();
        return;
    end

    vc.section('EDIT  ' .. f.name:upper());
    if buf_fight_name.idx ~= sel_fight then buf_fight_name[1] = f.name; buf_fight_name.idx = sel_fight; end
    imgui.TextColored(C.dim, 'Name'); imgui.SameLine(z(70));
    if input('##fname', buf_fight_name, 260) then
        local n = raid.clean(buf_fight_name[1], 40);
        if n ~= '' then f.name = n; store.save_fights(); end
    end
    imgui.SameLine(0, z(16));
    local fav_clicked, fav_y = check_box('ffav' .. sel_fight, f.fav == true);
    if fav_clicked then f.fav = (f.fav ~= true) or nil; store.save_fights(); end
    tip(f.fav == true and 'A favorite: it has its own Start button on the Raid Board. Click to take it off.'
        or 'Make it a favorite: it gets its own Start button on the Raid Board');
    imgui.SameLine();
    pcall(imgui.SetCursorPosY, fav_y);
    pcall(imgui.AlignTextToFramePadding);
    imgui.TextColored(f.fav == true and C.gold or C.dim, 'Favorite (quick start on the Raid Board)');
    local ex = imgui.GetCursorPosX();          -- the rows' left edge
    local JOBS_X = 164;                        -- where the job pickers start, on every row
    for p, party in ipairs(f.parties) do
        party.slots = party.slots or {};
        local lb = { party.label or '' };
        imgui.SetCursorPosX(ex);
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(C.mute, 'P' .. p);
        imgui.SameLine(ex + z(28));
        if input('##pl' .. p, lb, 126) then party.label = raid.clean(lb[1], 20); store.save_fights(); end
        for s = 1, data.SLOTS do
            if s == 1 then imgui.SameLine(ex + z(JOBS_X)); else imgui.SameLine(); end
            local nr = req_picker('f' .. p .. '_' .. s, data.norm_req(party.slots[s]), 74);
            if nr ~= nil then party.slots[s] = nr; store.save_fights(); end
        end
    end
    local full = #f.parties >= data.MAX_PARTIES;
    if vc.button('Add party##f') then
        if full then
            raid.warn(('An alliance holds %d parties: put everyone else on Standby (below).'):format(data.MAX_PARTIES));
        else
            f.parties[#f.parties + 1] = { label = 'Party ' .. (#f.parties + 1), slots = { '', '', '', '', '', '' } };
            store.save_fights();
        end
    end
    tip(full and ('An alliance holds %d parties: Standby (below) takes everyone else'):format(data.MAX_PARTIES)
             or ('Adds party %d (up to %d)'):format(#f.parties + 1, data.MAX_PARTIES));
    if #f.parties > 1 then
        imgui.SameLine();
        if vc.button('Remove last party##f') then f.parties[#f.parties] = nil; store.save_fights(); end
    end

    -- Standby, Outside Heal and Outside Add (6 slots each): the fight's own, or the defaults until one is changed
    imgui.Dummy({ 1, z(6) });
    local function extra_row(tag, title, key, defaults, from, to)
        local cur = (f[key] and f[key].slots) or defaults;
        imgui.SetCursorPosX(ex);
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(C.mute, tag);
        imgui.SameLine(ex + z(28));
        imgui.TextColored(C.dim, title);
        for s = from, to do
            if s == from then imgui.SameLine(ex + z(JOBS_X)); else imgui.SameLine(); end
            local nr = req_picker('f' .. key .. s, data.norm_req(cur[s]), 74);
            if nr ~= nil then
                if f[key] == nil then f[key] = { slots = store.copy(defaults) }; end
                f[key].slots[s] = nr;
                store.save_fights();
            end
        end
    end
    local sb_def, oh_def, oa_def = raid.default_standby_slots(), raid.default_outside_slots(), raid.default_outside_add_slots();
    extra_row('SB', 'Standby', 'standby', sb_def, 1, data.SB_SLOTS);
    extra_row('OH', 'Outside Heal', 'outside', oh_def, 1, data.SLOTS);
    extra_row('OA', 'Outside Add', 'outside_add', oa_def, 1, data.SLOTS);
    imgui.Dummy({ 1, z(4) });
    local own = f.standby or f.outside or f.outside_add;
    if own then
        if vc.button('Defaults##fextra') then f.standby, f.outside, f.outside_add = nil, nil, nil; store.save_fights(); end
        tip('Back to the defaults: standby takes anyone, outside heal 2 healers, outside add unused');
        imgui.SameLine();
    end
    imgui.TextColored(C.mute, own and 'Used on the board with this fight.'
        or 'Defaults: using this fight keeps the board\'s own standby, outside heal and outside add. Outside Add slots start unused: pick jobs to use it.');

    vc.section('COMMENTS', 'saved with the fight');
    if buf_notes.idx ~= sel_fight then buf_notes[1] = f.notes or ''; buf_notes.idx = sel_fight; end
    if multiline('##fnotes', buf_notes, 120, 2048) then f.notes = buf_notes[1]; store.save_fights(); end
    vc.note('Strategy, gear, who pulls, what to bring. Shown on the Raid Board while this fight is used.');
end

--------------------------------------------------------------------------------
-- Settings and help
--------------------------------------------------------------------------------
local function page_settings()
    local cfg = store.me.cfg;
    vc.title('Settings');
    local changed = false;

    vc.section('LEADER');
    vc.label_row('Also tell each member their assignment', 250);
    local v = vc.seg('tells', { { 'off', 'Off' }, { 'nonaddon', 'No-addon only' }, { 'all', 'Everyone' } }, cfg.tells);
    if v then cfg.tells = v; changed = true; end
    vc.label_row('Seconds between lines sent', 200);
    v = vc.slider('delay', cfg.delay, 1.5, 6.0, 0.5, '%.1f s', 150);
    if v then cfg.delay = v; changed = true; end
    v = vc.switch_row('bot', 'Answer "!rr" tells (players without the addon)', cfg.bot);
    if v ~= nil then cfg.bot = v; changed = true; end
    vc.note('Party chat reaches the whole alliance once it is formed. Before that, use a linkshell the raid shares; members answer by tell either way.');

    vc.section('MEMBER');
    vc.label_row('When a leader runs a raid check', 250);
    v = vc.seg('reply', { { 'ask', 'Ask me' }, { 'auto', 'Send my jobs' }, { 'off', 'Ignore' } }, cfg.poll_reply);
    if v then cfg.poll_reply = v; changed = true; end
    v = vc.switch_row('popup', 'Pop up my assignment when it arrives', cfg.popup);
    if v ~= nil then cfg.popup = v; changed = true; end
    v = vc.switch_row('join', 'On joining an alliance, ask me to check my jobs', cfg.check_join);
    if v ~= nil then cfg.check_join = v; changed = true; end

    vc.section('CHAT');
    v = vc.switch_row('hide', "Hide the addon's own tells from the chat log", cfg.hide_proto);
    if v ~= nil then cfg.hide_proto = v; changed = true; end

    vc.section('DEBUG');
    v = vc.switch_row('debugchat', 'Show every tell and chat line (hide nothing)', cfg.debug_chat == true);
    if v ~= nil then cfg.debug_chat = v; changed = true; end
    if cfg.debug_chat == true then
        vc.note('Debug is on: every raid check, sign-up, assignment and party leader tell, their echoes and "tell not received" lines show in chat, as well as the addon\'s own summaries. Turn it off for raids.');
    end

    if changed then store.save(); end
    pui.settings();
end

local function page_help()
    vc.title('Raid Roles', 'help');
    vc.section('MEMBERS');
    vc.note('1. My Jobs: pick your main jobs, best first. For each one rate your gear (BIS, GOOD, TEMU) and pick up to 5 subjobs. Saved for this character.');
    vc.note('2. When your leader runs a raid check, confirm your jobs (or let Settings send them automatically).');
    vc.note('3. Your party and job arrive on My Assignment and in a pop-up. Click Got it so the leader sees you are ready.');
    vc.section('LEADERS');
    vc.note('1. Fights: pick or build a composition (up to 3 parties of 6; slots take a job or a role such as Tank).');
    vc.note('2. Raid Board: Raid check ALL asks everyone for their jobs. Raid check: Not Received / Not Confirmed asks only who is missing: before the post, alliance members who have not sent their jobs; after it, whoever did not get their assignment (offline, zoning) or has not confirmed it.');
    vc.note('3. Auto assign fills the board as answers come in (best gear, then their preference, then the slot\'s subjob); Manual lets you place each member. Lock a slot to keep it. Everyone left over is on Standby.');
    vc.note('4. Post assignments puts every party in the chat channels picked beside it (one or more), and tells the members (Settings). Raid check and Post assignments first show where they go and who gets a tell: Send or Cancel.');
    vc.section('WITHOUT THE ADDON');
    vc.note('Players without the addon sign up by sending the leader a tell. Each job is written JOB.GEAR/SUB/SUB, best job first, with a space between jobs. For example they would type:');
    local leader = (raid.get() and raid.my_name()) or 'Leadername';
    local example = { ('/tell %s !rr WHM.B/SCH/RDM BLM.G/WHM/SCH COR.T/WHM/NIN'):format(leader) };
    imgui.Dummy({ 1, z(2) });
    imgui.PushStyleColor(ImGuiCol_Text, C.gold);
    local ok = pcall(imgui.InputText, '##example', example, 128, ImGuiInputTextFlags_ReadOnly or 16384);
    if not ok then imgui.Text(example[1]); end
    imgui.PopStyleColor(1);
    tip('Select and Ctrl+C to copy it for someone');
    imgui.Dummy({ 1, z(2) });
    imgui.TextColored(C.dim, 'Which means:');
    vc.stat('  WHM.B/SCH/RDM', '1st choice WHM, BIS gear, can sub SCH or RDM', C.text, 170);
    vc.stat('  BLM.G/WHM/SCH', '2nd choice BLM, GOOD gear, can sub WHM or SCH', C.text, 170);
    vc.stat('  COR.T/WHM/NIN', '3rd choice COR, TEMU gear, can sub WHM or NIN', C.text, 170);
    imgui.Dummy({ 1, z(2) });
    vc.note('.B = BIS, .G = GOOD, .T = TEMU (leave it off if unsure). Up to 5 subjobs per job. Leaving out the subjobs is fine too:  !rr WHM BLM COR');
    vc.stat('  !rr', 'what is my assignment? (party, job and subjob, or standby number)', C.text, 170);
    vc.stat('  !rr help', 'the leader replies with how to sign up', C.text, 170);
    vc.note('Sending a new !rr sign-up replaces the old one. The leader\'s addon answers automatically, by tell. '
        .. 'All of these also work typed in party chat (e.g. "!rr help"), and !RR in capitals works too.');
    vc.section('COMMANDS');
    for _, c in ipairs({
        { '/roles', 'open or close this window' },
        { '/roles jobs WHM.B/SCH BLM/WHM', 'set your jobs, gear and subjobs' },
        { '/roles reply', 'send your jobs for the last raid check' },
        { '/roles confirm', 'open the raid check window: send your jobs to anyone (it shows when they are received)' },
        { '/roles me', 'show your assignment (opens its window)' },
        { '/roles fight <name>', 'leader: start a raid with a saved fight' },
        { '/roles check | auto | post | nudge', 'leader: raid check, auto-fill, post, nudge' },
        { '/roles add <name> <jobs>', 'leader: register someone by hand' },
    }) do vc.stat(c[1], c[2], C.dim, 230); end
    for _, c in ipairs(pui.COMMANDS) do vc.stat(c[1], c[2], C.dim, 230); end
    pui.help();
end

--------------------------------------------------------------------------------
-- The pop-ups
--------------------------------------------------------------------------------
--- One line about a send ([RR:GOT] confirmation): text, colour. nil when nothing was sent this session.
send_status_line = function ()
    local a = raid.send_status();
    if a == nil then return nil; end
    local who = a.leader or a.from or 'the leader';
    if a.state == 'sending' then
        return ('Sending tell %d of %d to %s...'):format(math.min(a.sent + 1, a.n), a.n, a.party and 'party chat' or who), C.gold;
    elseif a.state == 'waiting' then
        return ('All %d tells sent. Waiting for %s to confirm...'):format(a.n, who), C.dim;
    elseif a.state == 'done' then
        return ('Confirmed: %s got all %d tells. Your %d jobs are on their board.'):format(who, a.n, a.jobs), C.good;
    elseif a.state == 'partial' then
        return ('%s got only %d of %d tells (missing part %s).'):format(who, a.got or 0, a.n, tostring(a.missing or '?'):gsub('%.', ', ')), C.bad;
    elseif a.state == 'missed' then
        return ('%s did not get your tells (offline or zoning).'):format(who), C.bad;
    elseif a.state == 'timeout' then
        return ('No confirmation from %s. The tells went out, but their raid board may be closed, or they run Raid Roles older than 1.4.0.'):format(who), C.gold;
    end
    return nil;
end

local function page_sending()
    local a = raid.send_status();
    if a == nil then watching = false; return; end
    local busy = a.state == 'sending' or a.state == 'waiting';
    vc.title(a.state == 'done' and 'Jobs received' or (busy and 'Sending your jobs' or 'Not confirmed'));
    imgui.TextColored(C.dim, ('To %s  -  %d job%s in %d tell%s'):format(a.leader or 'party chat', a.jobs, a.jobs == 1 and '' or 's', a.n, a.n == 1 and '' or 's'));
    imgui.Dummy({ 1, z(6) });
    local txt, col = send_status_line();
    pcall(imgui.PushTextWrapPos, 0);
    imgui.TextColored(col or C.text, txt or '');
    pcall(imgui.PopTextWrapPos);
    if a.state == 'sending' then vc.progress(a.sent / math.max(1, a.n));
    elseif a.state == 'waiting' then vc.progress(1); end
    imgui.Dummy({ 1, z(8) });
    if not busy and a.state ~= 'done' and a.leader then
        if vc.button('Send again', 'primary') then raid.send_jobs(a.leader, a.id ~= '*' and a.id or nil); end
        imgui.SameLine();
    end
    if vc.button(busy and 'Hide' or 'Close') then watching = false; pwin.open[1] = false; end
    if busy then tip('The send keeps going; My Jobs shows when it is confirmed'); end
end

--- Shows the send's progress in the prompt window.
function ui.watch_send()
    watching = true;
    pwin.open[1] = true;
end

local function page_prompt()
    if watching then page_sending(); return; end
    local p = raid.pending or manual;
    if p == nil then pwin.open[1] = false; return; end
    local function done() raid.pending, manual = nil, nil; pwin.open[1] = false; end
    if p.manual then
        vc.title('Send my jobs');
        imgui.TextColored(C.dim, 'Are these the jobs you can play? Pick who gets them below.');
    elseif p.join then
        vc.title('You joined an alliance');
        imgui.TextColored(C.dim, 'Are these still the jobs you can play?');
    else
        vc.title('Raid check');
        imgui.TextColored(C.text, ('%s is gathering jobs for %s.'):format(p.leader or '?', p.fight or 'a raid'));
    end
    imgui.Dummy({ 1, z(4) });
    local jobs = store.me.jobs;
    if #jobs == 0 then
        imgui.TextColored(C.bad, 'You have no jobs saved yet.');
    else
        for i, j in ipairs(jobs) do
            chip(('%d  %s'):format(i, j), i == 1 and C.on or C.seg);
            local g = data.gear_label(store.me.gear[j]);
            if g ~= '' then imgui.SameLine(); imgui.TextColored(C.gold, g); end
            local subs = store.me.subs[j] or {};
            for _, sj in ipairs(subs) do imgui.SameLine(); chip('/' .. sj, vc.alpha(C.teal, 0.45)); end
            if #subs == 0 then imgui.SameLine(); imgui.TextColored(C.mute, 'no subjobs picked'); end
        end
    end
    imgui.Dummy({ 1, z(8) });

    -- who gets the jobs: the leader by default; type a name or pick one from the party / alliance
    if send_for ~= p then
        send_for = p;
        send_to[1] = p.leader or raid.known_leader() or '';
    end
    if #jobs > 0 then
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(C.dim, 'Send to');
        imgui.SameLine();
        input('##rr_sendto', send_to, 160, 'Leader\'s name');
        tip('Type a name, or pick one from your party or alliance');
        imgui.SameLine();
        if vc.button('Pick from party') then imgui.OpenPopup('##rr_sendto_pick'); end
        tip('Everyone in your party and alliance');
        if imgui.BeginPopup('##rr_sendto_pick') then
            local me = raid.my_name();
            local lead = p.leader or raid.known_leader();
            if lead and lead ~= me then
                imgui.TextColored(C.mute, 'LEADER');
                if imgui.Selectable(lead .. '##sl', raid.cap(send_to[1]) == lead) then send_to[1] = lead; end
            end
            local a = raid.alliance();
            local blocks = { {}, {}, {} };
            for name, m in pairs(a) do
                if name ~= me and blocks[m.block] then table.insert(blocks[m.block], { name = name, m = m }); end
            end
            local any = false;
            for b, list in ipairs(blocks) do
                if #list > 0 then
                    any = true;
                    table.sort(list, function (x, y) return x.m.idx < y.m.idx; end);
                    imgui.TextColored(C.mute, b == 1 and 'YOUR PARTY' or ('PARTY %d'):format(b));
                    for _, e in ipairs(list) do
                        local job = e.m.job and ('  ' .. e.m.job .. (e.m.sub and ('/' .. e.m.sub) or '')) or '';
                        if imgui.Selectable(('%s%s##sp%s'):format(e.name, job, e.name), raid.cap(send_to[1]) == e.name) then send_to[1] = e.name; end
                    end
                end
            end
            if not any and not (lead and lead ~= me) then imgui.TextColored(C.mute, 'Nobody else in your party.'); end
            imgui.EndPopup();
        end
        imgui.Dummy({ 1, z(4) });
    end

    local to = raid.cap(send_to[1] or '');
    if #jobs > 0 and to ~= '' then
        local label = ((p.join or p.manual) and 'Looks good - send to ' or 'Send these to ') .. to;
        if vc.button(label, 'primary') then
            -- the raid id only means something to the leader who sent the check; anyone else gets '*'
            -- (whatever raid they are running)
            local id = (to == p.leader) and p.id or nil;
            if raid.send_jobs(to, id) then
                raid.pending, manual = nil, nil;
                if to == raid.my_name() then pwin.open[1] = false; else ui.watch_send(); end   -- your own board: no tells to watch
            end
        end
        imgui.SameLine();
    elseif (p.join or p.manual) and #jobs > 0 then
        if vc.button('Looks good', 'primary') then done(); end
        tip('Close this without sending (type a name above to send your jobs)');
        imgui.SameLine();
    end
    if vc.button('Edit my jobs') then win.open[1] = true; win.page = 'jobs'; pwin.open[1] = false; end
    imgui.SameLine();
    if vc.button('Not now') then done(); end
end

local function page_banner()
    local w = raid.waiting();
    if w then
        draw_waiting(w, 22);
        imgui.Dummy({ 1, z(8) });
        if vc.button('Close') then awin.open[1] = false; end
        return;
    end
    local m = raid.mine();
    local head, has_job = nil, false;
    if m then head, has_job = my_role(m); end
    if head == nil then   -- opened by hand with no assignment yet
        vc.title('No assignment yet');
        imgui.TextColored(C.dim, 'When the leader posts the parties, your party and job show here.');
        imgui.Dummy({ 1, z(8) });
        if vc.button('Send my jobs') then ui.open_prompt(); awin.open[1] = false; end
        imgui.SameLine();
        if vc.button('Close') then awin.open[1] = false; end
        return;
    end
    imgui.TextColored(C.dim, ('%s  -  from %s'):format(m.fight or 'Raid', m.leader or '?'));
    big(head:sub(1, 1) .. head:sub(2):lower(), has_job and C.text or C.mute, 26);
    if has_job then
        imgui.SameLine();
        big(m.job or '?', C.gold, 26);
        if (m.sub or '') ~= '' then imgui.SameLine(); big('/ ' .. m.sub, C.teal, 26); end
        if m.standby then imgui.TextColored(C.dim, 'Stay ready: the leader will call you in if a slot opens.');
        elseif m.party == data.OH then imgui.TextColored(C.dim, 'Heal from outside the alliance: do not join a party.');
        elseif m.party == data.OA then imgui.TextColored(C.dim, 'Outside add: stay out of the alliance.');
        elseif m.label and m.label ~= '' then imgui.TextColored(C.teal, m.label); end
        local cur, cur_sub = raid.my_job(), raid.my_sub();
        local now = data.job_sub(cur or '?', cur_sub);
        if cur == m.job and ((m.sub or '') == '' or cur_sub == m.sub) then imgui.TextColored(C.good, 'You are already on ' .. now .. '.');
        else imgui.TextColored(C.bad, ('Change job: you are on %s.'):format(now)); end
    else
        imgui.TextColored(C.dim, 'You are registered but have no role yet.');
    end
    draw_party_lead(m);
    imgui.Dummy({ 1, z(6) });
    if not m.acked then
        if vc.button('Got it', 'primary') then raid.ack(); end   -- confirms; the window stays open
        tip('Tells the leader you have your assignment (Close closes this window)');
        imgui.SameLine();
    else
        pcall(imgui.AlignTextToFramePadding);
        imgui.TextColored(C.good, 'Confirmed');
        imgui.SameLine();
    end
    if vc.button('Whole raid') then win.open[1] = true; win.page = 'mine'; awin.open[1] = false; end
    imgui.SameLine();
    if vc.button('Close') then awin.open[1] = false; end
end

--------------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------------
local PAGES = {
    jobs = page_jobs, mine = page_mine,
    board = page_board, roll = page_roll, tells = page_tells, fights = page_fights, zerg = page_zerg,
    pops = pui.page_pops, pophist = pui.page_history,
    settings = page_settings, help = page_help,
};
local SUB = {
    jobs = 'My Jobs', mine = 'My Assignment', board = 'Raid Board', roll = 'Roll Call', tells = 'Tell Lists',
    fights = 'Fights', zerg = 'Zerg', pops = 'Pop Rolls', pophist = 'Pop History',
    settings = 'Settings', help = 'Help',
};

local function sidebar(nav)
    nav.caption('MEMBER');
    if nav.head('star', 'My Jobs', win.page == 'jobs') then win.page = 'jobs'; end
    nav.tip('Pick the jobs you can play');
    if nav.head('equip', 'My Assignment', win.page == 'mine') then win.page = 'mine'; end
    if nav.item('Send my jobs...', pwin.open[1]) then ui.open_prompt(); end
    nav.tip('Open the raid check window: confirm your jobs and send them to a leader');
    if nav.item('Assignment pop-up', awin.open[1]) then if awin.open[1] then awin.open[1] = false; else ui.open_banner(); end end
    nav.tip('Open the small window with your party and job');
    nav.caption('LEADER');
    if nav.head('widget', 'Raid Board', win.page == 'board') then win.page = 'board'; end
    if nav.head('list', 'Roll Call', win.page == 'roll') then win.page = 'roll'; end
    if nav.item('Tell Lists', win.page == 'tells') then win.page = 'tells'; end
    nav.tip('Saved lists of names the raid check is told to, each checked or not');
    if nav.head('files', 'Fights', win.page == 'fights') then win.page = 'fights'; end
    if nav.head('spark', 'Zerg', win.page == 'zerg') then win.page = 'zerg'; end
    nav.tip('Bard and corsair rotation through the parties');
    if nav.head('play', 'Pop Rolls', win.page == 'pops') then win.page = 'pops'; end
    nav.tip('A /random roll call that builds the pop order');
    if nav.item('Pop History', win.page == 'pophist') then win.page = 'pophist'; end
    nav.gap(8);
    if nav.head('gear', 'Settings', win.page == 'settings') then win.page = 'settings'; end
    if nav.head('about', 'Help', win.page == 'help') then win.page = 'help'; end
end

function ui.init()
    local s = tonumber(store.me.cfg.ui_scale) or 1;
    win.scale, pwin.scale, awin.scale = s, s, s;
    raid.events.on_poll = function () pwin.open[1] = true; end
    raid.events.on_assigned = function ()
        if store.me.cfg.popup then awin.open[1] = true; end
    end
    raid.events.on_ended = function ()   -- the raid is over: its pop-ups close
        awin.open[1] = false;
        pwin.open[1] = false;
    end
    raid.events.on_zerg = function ()
        if store.me.cfg.popup then win.open[1] = true; win.page = 'mine'; end
    end
    pui.init(win);
end

function ui.toggle(page)
    if page then win.page = page; win.open[1] = true; return; end
    win.open[1] = not win.open[1];
end

function ui.show_banner() awin.open[1] = true; end
function ui.show_prompt() pwin.open[1] = true; end

--- Opens the raid check window by hand: a waiting check if there is one, else "Send my jobs"
--- to the last leader (the Send to box picks anyone else).
function ui.open_prompt()
    if raid.pending == nil then
        local lead, id = raid.known_leader();
        manual = { manual = true, leader = lead, id = id };
        send_for = nil;   -- fill the Send to box again
    end
    pwin.open[1] = true;
end

--- Opens the assignment window (it says so when there is no assignment yet).
function ui.open_banner() awin.open[1] = true; end

function ui.render()
    if store.me == nil then return; end
    vc.window(win, {
        id = 'raidroles', title = 'Raid Roles', size = { 1060, 680 }, min = { 900, 460 },
        pages = PAGES, scaler = true, on_scale = save_scale,
        subtitle = function (page) return SUB[page]; end,
        header_right = function ()
            local pt, pc = pui.header();
            if pt then return pt, pc; end
            local r = raid.get();
            if r then return ('Raid %s  -  %s'):format(r.id, r.fight), C.gold; end
            return '', nil;
        end,
        sidebar = sidebar,
    });
    vc.window(pwin, {
        id = 'raidroles_prompt', title = 'Raid Roles', size = { 520, 320 }, min = { 420, 220 },
        pages = { main = page_prompt }, subtitle = function () return 'Raid check'; end,
    });
    vc.window(awin, {
        id = 'raidroles_assign', title = 'Raid Roles', size = { 400, 230 }, min = { 340, 200 },
        pages = { main = page_banner }, subtitle = function () return 'Your assignment'; end,
    });
end

return ui;
