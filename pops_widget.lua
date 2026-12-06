--[[
raidroles - the Pop Rolls dice widget: two small dice that float on screen.

    click the dice        show / hide the pop order under it (#, name, roll, pops)
    drag the dice         move it (it remembers where)
    the knight            opens / closes the Raid Roles window (right-click: the same menu as the dice)
    right-click the dice  Open Pop Rolls, Open Raid Roles, Send my jobs, My assignment, Call up, Next, Post order, Hide the dice
    in the list           - / + pops, arrows to move up / down, x to remove (as in the window)
    the corner triangle   drag to make the widget bigger or smaller (right-click it: back to 100%)
    < 100% > at the top   the same, in steps of 5% (as on the Raid Roles window)

While rolls are open the dice turn gold and tumble, and the list shows the live rolls with the seconds left.
--]]

require('common');
local imgui = require('imgui');
local vc    = require('vcmenu');
local store = require('store');
local pops  = require('pops');

local C = vc.colors;
local xy = vc.xy;
local widget = {};

local MAX_ROWS = 30;      -- rows shown before "+N more"
local sc = 1;             -- the widget's scale (cfg.widget_scale)
local SCALE_MIN, SCALE_MAX = 0.6, 2.0;
local function W(n) return n * sc; end

local dragged = false;    -- the dice was dragged since the mouse went down (so it is not a click)
local moved   = false;    -- the position changed and is not saved yet
local OPEN    = { true };  -- the window's open flag (it has no close button)
local grip    = nil;      -- while the corner triangle is dragged: { s = scale, w = width } when it started

local DICE_W, DICE_H = 38, 30   -- the two-dice button (at 100%)
local STEP_W = 92               -- the < 100% > box

local PIPS = {
    { { 0, 0 } },
    { { -0.25, -0.25 }, { 0.25, 0.25 } },
    { { -0.25, -0.25 }, { 0, 0 }, { 0.25, 0.25 } },
    { { -0.25, -0.25 }, { 0.25, -0.25 }, { -0.25, 0.25 }, { 0.25, 0.25 } },
    { { -0.25, -0.25 }, { 0.25, -0.25 }, { 0, 0 }, { -0.25, 0.25 }, { 0.25, 0.25 } },
    { { -0.25, -0.25 }, { 0.25, -0.25 }, { -0.25, 0 }, { 0.25, 0 }, { -0.25, 0.25 }, { 0.25, 0.25 } },
};

--- One die, centred on cx, cy, turned by `ang` (radians), showing `face`.
local function draw_one(dl, cx, cy, size, ang, face, tint, hov)
    local ca, sa = math.cos(ang), math.sin(ang);
    local function P(u, v)
        local px, py = u * size, v * size;
        return { cx + px * ca - py * sa, cy + px * sa + py * ca };
    end
    local a, b, c, d = P(-0.5, -0.5), P(0.5, -0.5), P(0.5, 0.5), P(-0.5, 0.5);
    dl:AddQuadFilled(a, b, c, d, vc.u32({ 0.09, 0.11, 0.15, 1 }));            -- solid, so the front die hides the back one
    dl:AddQuadFilled(a, b, c, d, vc.u32(vc.alpha(tint, hov and 0.30 or 0.18)));
    dl:AddQuad(a, b, c, d, vc.u32(tint), 1.5);
    local pc, pr = vc.u32(hov and C.text or tint), math.max(1.2, size * 0.085);
    for _, q in ipairs(PIPS[face] or PIPS[5]) do dl:AddCircleFilled(P(q[1], q[2]), pr, pc, 10); end
end

local tumble = { t = 0, a = 3, b = 5 };   -- the faces shown while rolling (changed every so often)

--- Two dice, tilted as if just thrown; while rolls are open they tumble.
local function draw_dice(dl, x, y, tint, hov)
    local now = os.clock();
    local angA, angB, fa, fb = -0.30, 0.38, 3, 5;
    if pops.session then
        if now - tumble.t > 0.14 then
            tumble.t, tumble.a, tumble.b = now, math.random(1, 6), math.random(1, 6);
        end
        angA = angA + math.sin(now * 7.0) * 0.55;
        angB = angB + math.sin(now * 6.1 + 1.3) * 0.65;
        fa, fb = tumble.a, tumble.b;
    end
    draw_one(dl, x + W(25), y + W(11), W(14), angB, fb, tint, hov);   -- the one behind, up and to the right
    draw_one(dl, x + W(13), y + W(18), W(16), angA, fa, tint, hov);   -- the one in front
end

local function draw_check(dl, x, cy, col)
    local e = W(4);
    dl:AddLine({ x, cy }, { x + e * 0.8, cy + e * 0.8 }, col, 1.8);
    dl:AddLine({ x + e * 0.8, cy + e * 0.8 }, { x + e * 2.2, cy - e * 0.9 }, col, 1.8);
end

--- A small icon button: 'up', 'down', 'minus', 'plus' or 'x' (as on the Pop Order page). Returns clicked.
local function glyph_button(id, kind, enabled, tiptext)
    local s = W(20);
    local x, y = vc.screen_pos();
    local hit = imgui.InvisibleButton('##rcw_gb' .. id, { s, s });
    local hov = imgui.IsItemHovered();
    pcall(function()
        local dl = imgui.GetWindowDrawList();
        if hov and enabled then dl:AddRectFilled({ x, y }, { x + s, y + s }, vc.u32({ 1, 1, 1, 0.08 }), W(4)); end
        local c;
        if not enabled then c = vc.alpha(C.mute, 0.35);
        elseif kind == 'x' then c = hov and C.bad or C.dim;
        else c = hov and C.text or C.acc; end
        c = vc.u32(c);
        local cx, cy, e = x + s / 2, y + s / 2, W(4);
        if kind == 'up' then
            dl:AddTriangleFilled({ cx, cy - e }, { cx + e, cy + e * 0.7 }, { cx - e, cy + e * 0.7 }, c);
        elseif kind == 'down' then
            dl:AddTriangleFilled({ cx - e, cy - e * 0.7 }, { cx + e, cy - e * 0.7 }, { cx, cy + e }, c);
        elseif kind == 'minus' or kind == 'plus' then
            dl:AddCircle({ cx, cy }, s / 2 - W(2), c, 16, 1.2);
            dl:AddLine({ cx - e * 0.8, cy }, { cx + e * 0.8, cy }, c, 1.6);
            if kind == 'plus' then dl:AddLine({ cx, cy - e * 0.8 }, { cx, cy + e * 0.8 }, c, 1.6); end
        else
            dl:AddLine({ cx - e, cy - e }, { cx + e, cy + e }, c, 1.5);
            dl:AddLine({ cx - e, cy + e }, { cx + e, cy - e }, c, 1.5);
        end
    end);
    if hov and enabled and tiptext then imgui.SetTooltip(tiptext); end
    return hit and enabled;
end

local function menu()
    if not imgui.BeginPopup('##rcw_menu') then return; end
    local o = pops.data().order;
    if imgui.MenuItem('Open Pop Rolls') then widget.open_main(); end
    if imgui.MenuItem('Open Raid Roles') then widget.open_roles(); end
    if imgui.MenuItem('Send my jobs...') then widget.open_prompt(); end
    if imgui.MenuItem('My assignment') then widget.open_banner(); end
    imgui.Separator();
    if pops.session then
        if imgui.MenuItem('Stop rolls (keep them)') then pops.close(false); end
        if imgui.MenuItem('Cancel rolls') then pops.cancel(); end
    else
        if imgui.MenuItem(('Start rolls (%ds)'):format(pops.cfg().duration)) then pops.start(); end
        if #o > 0 then
            if imgui.MenuItem('Call up') then pops.call(); end
            if imgui.MenuItem('Next') then pops.next(); end
            if imgui.MenuItem('Back') then pops.back(); end
            if imgui.MenuItem('Post order') then pops.post_order(); end
        end
    end
    imgui.Separator();
    if imgui.MenuItem('Hide the dice') then widget.set_shown(false); end
    imgui.EndPopup();
end

--- The dice button. Click: show / hide the list. Drag: move. Right-click: the menu.
local function dice()
    local cfg = pops.cfg();
    local x, y = vc.screen_pos();
    local clicked = imgui.InvisibleButton('##rcw_dice', { W(DICE_W), W(DICE_H) });
    local hov = imgui.IsItemHovered();

    if imgui.IsItemActive() and imgui.IsMouseDragging(0, 3) then
        local dx, dy = xy(imgui.GetMouseDragDelta(0, 0));
        if dx ~= 0 or dy ~= 0 then
            dragged = true;
            local wx, wy = xy(imgui.GetWindowPos());
            pcall(imgui.SetWindowPos, { wx + dx, wy + dy });
            pcall(imgui.ResetMouseDragDelta, 0);
        end
    end
    if clicked and not dragged then
        cfg.widget_open = not cfg.widget_open;
        store.save();
    end
    if imgui.IsItemClicked(1) then imgui.OpenPopup('##rcw_menu'); end

    local tint = C.acc;
    if pops.session then   -- rolls open: gold, pulsing
        tint = vc.alpha(C.gold, 0.65 + 0.35 * math.abs(math.sin(os.clock() * 3)));
    end
    pcall(draw_dice, imgui.GetWindowDrawList(), x, y, tint, hov);
    if hov and not imgui.IsItemActive() then
        imgui.SetTooltip((cfg.widget_open and 'Hide' or 'Show') .. ' the pop order\nDrag to move  -  right-click for more');
    end
    if not imgui.IsMouseDown(0) then dragged = false; end   -- after the click check: a new press starts clean
    menu();
end

--- The header beside the dice: "Pop Order  8" or "Rolls open  42 s", centred on the dice.
local function header()
    local s = pops.session;
    imgui.SameLine(0, W(8));
    local ty = imgui.GetCursorPosY() + (W(DICE_H) - imgui.GetFontSize()) / 2;
    local first = true;
    local function seg(col, t)
        if not first then imgui.SameLine(0, W(8)); end
        first = false;
        pcall(imgui.SetCursorPosY, ty);
        imgui.TextColored(col, t);
    end
    if s then
        seg(C.gold, ('Rolls open  %d s'):format(math.ceil(pops.left())));
        seg(C.dim, ('%d in'):format(#s.list));
    else
        seg(C.text, 'Pop Order');
        seg(C.dim, tostring(#pops.data().order));
        local g = pops.goal();
        if g > 1 then seg(C.mute, ('%d pops each'):format(g)); end
    end
    imgui.SameLine(0, 0);
    local hx = imgui.GetCursorPosX();   -- where the header text ends
    imgui.NewLine();
    return hx;
end

--- The size box at the top right, as on the Raid Roles window: < 100% >, 60% to 200% in steps of 5%.
local function stepper(bx, by)
    local cfg = pops.cfg();
    local sw, bh, g = W(STEP_W), W(24), W(20);
    local dl = imgui.GetWindowDrawList();
    imgui.SetCursorPos({ bx, by });
    local x, y = vc.screen_pos();
    pcall(function() dl:AddRect({ x, y }, { x + sw, y + bh }, vc.u32(C.line), W(6), 0, 1); end);

    local function arrow(ox, kind, t)
        imgui.SetCursorPos({ bx + ox, by + (bh - g) / 2 });
        local gx, gy = vc.screen_pos();
        local hit = imgui.InvisibleButton('##rcw_sc' .. kind, { g, g });
        local hov = imgui.IsItemHovered();
        pcall(function()
            if hov then dl:AddRectFilled({ gx, gy }, { gx + g, gy + g }, vc.u32({ 1, 1, 1, 0.07 }), W(4)); end
            local c, e = vc.u32(hov and C.text or C.dim), W(4);
            local mx, my = gx + g / 2, gy + g / 2;
            local d = (kind == 'down') and 1 or -1;
            dl:AddLine({ mx + d * e * 0.5, my - e }, { mx - d * e * 0.5, my }, c, 1.5);
            dl:AddLine({ mx - d * e * 0.5, my }, { mx + d * e * 0.5, my + e }, c, 1.5);
        end);
        if hov then imgui.SetTooltip(t); end
        return hit;
    end
    local new = nil;
    if arrow(W(2), 'down', 'Smaller') then new = sc - 0.05; end
    if arrow(sw - g - W(2), 'up', 'Bigger') then new = sc + 0.05; end
    pcall(function()
        local txt = ('%d%%'):format(math.floor(sc * 100 + 0.5));
        local tw, th = xy(imgui.CalcTextSize(txt));
        dl:AddText({ x + (sw - tw) / 2, y + (bh - th) / 2 }, vc.u32(C.text), txt);
    end);
    if new then
        new = math.floor(new * 20 + 0.5) / 20;
        cfg.widget_scale = math.max(SCALE_MIN, math.min(SCALE_MAX, new));
        store.save();
    end
end

--- The pop order (or the live rolls), one line each, with the same controls as the Pop Order page:
--- - / + pops, up / down, x remove (while rolls are open: x only). Returns the list's width.
local function rows(min_w)
    local s = pops.session;
    local list = pops.list();
    local cur = (s == nil) and pops.current() or nil;
    local goal = pops.goal();
    local fh = imgui.GetFontSize();
    local B = W(20);                          -- a glyph button
    local rh = math.max(fh + W(7), B + W(4));

    local namew = W(80);
    for i, e in ipairs(list) do
        if i > MAX_ROWS then break; end
        namew = math.max(namew, (xy(imgui.CalcTextSize(e.name))));
    end
    namew = math.min(namew, W(150));
    local CNUM, CNAME = W(8), W(30);
    local CROLL = CNAME + namew + W(10);
    local CPOP  = CROLL + W(38);              -- [-] n [+]
    local CACT  = s and CPOP or (CPOP + B * 2 + W(34) + W(10));   -- [up] [down] [x]
    local total = CACT + (s and B or (B * 3 + W(8)));
    total = math.max(total, min_w or 0);

    imgui.Dummy({ 1, W(2) });
    local x0 = imgui.GetCursorPosX();
    local dl = imgui.GetWindowDrawList();
    pcall(function()   -- a hairline under the header
        local sx, sy = vc.screen_pos();
        dl:AddLine({ sx, sy }, { sx + total, sy }, vc.u32(C.line), 1);
    end);
    imgui.Dummy({ total, W(3) });

    if #list == 0 then
        imgui.SetCursorPosX(x0 + CNUM);
        imgui.TextColored(C.mute, s and 'Waiting for rolls...' or 'No pop order yet.');
        return total;
    end

    local act = nil;   -- one edit per frame, applied after the list is drawn
    for i, e in ipairs(list) do
        if i > MAX_ROWS then
            imgui.SetCursorPosX(x0 + CNAME);
            imgui.TextColored(C.mute, ('+%d more (open Pop Rolls to see them)'):format(#list - MAX_ROWS));
            break;
        end
        local y = imgui.GetCursorPosY();
        local sx, sy = vc.screen_pos();
        local n = (s == nil) and pops.count(e) or 0;
        local done = (s == nil) and n >= goal;
        if i == cur then   -- up next: the accent row
            pcall(function()
                dl:AddRectFilled({ sx, sy }, { sx + total, sy + rh }, vc.u32(vc.alpha(C.acc, 0.13)), W(4));
                dl:AddRectFilled({ sx + 1, sy + W(4) }, { sx + W(4), sy + rh - W(4) }, vc.u32(C.acc), 1);
            end);
        end
        local col = C.text;
        if done then col = C.mute; elseif i == cur or (s and i == 1) then col = C.gold; end
        local ty = y + (rh - fh) / 2;
        local by = y + (rh - B) / 2;
        local function at(cx, t, c) imgui.SetCursorPos({ x0 + cx, ty }); imgui.TextColored(c, t); end
        local function btn(cx, id, kind, en, t)
            imgui.SetCursorPos({ x0 + cx, by });
            return glyph_button(id .. i, kind, en, t);
        end
        at(CNUM, tostring(i), done and C.mute or C.dim);
        at(CNAME, vc.fit_text(e.name, namew), col);
        at(CROLL, e.roll and tostring(e.roll) or '-', done and C.mute or C.dim);
        if s == nil then
            -- pops: - n +   (n/goal when pops each is over 1; green once they have them all)
            if btn(CPOP, 'pm', 'minus', n > 0, 'One less pop for ' .. e.name) then act = { 'pops', i, n - 1 }; end
            local txt = (goal > 1) and ('%d/%d'):format(n, goal) or tostring(n);
            local tw = xy(imgui.CalcTextSize(txt));
            at(CPOP + B + W(17) - tw / 2, txt, done and C.good or (n > 0 and C.text or C.mute));
            if btn(CPOP + B + W(34), 'pp', 'plus', n < 99, 'One more pop for ' .. e.name) then act = { 'pops', i, n + 1 }; end
            -- up / down / remove
            if btn(CACT, 'u', 'up', i > 1, 'Move up') then act = { 'move', i, i - 1 }; end
            if btn(CACT + B + W(4), 'd', 'down', i < #list, 'Move down') then act = { 'move', i, i + 1 }; end
            if btn(CACT + B * 2 + W(8), 'x', 'x', true, 'Remove ' .. e.name) then act = { 'remove', i }; end
        else
            if btn(CACT, 'x', 'x', true, 'Remove ' .. e.name) then act = { 'remove', i }; end
        end
        imgui.SetCursorPos({ x0, y + rh });
    end
    imgui.Dummy({ total, 1 });

    if act then
        if act[1] == 'move' then pops.move(act[2], act[3]);
        elseif act[1] == 'pops' then pops.set_count(act[2], act[3]);
        elseif act[1] == 'remove' then pops.remove(act[2]); end
    end
    return total;
end

--- The triangle in the bottom-right corner: drag it to scale the widget; right-click for 100%.
local function scale_grip(total)
    local cfg = pops.cfg();
    local g = W(13);
    local x0 = imgui.GetCursorPosX();
    imgui.SetCursorPos({ x0 + total - g + W(4), imgui.GetCursorPosY() - W(2) });
    local x, y = vc.screen_pos();
    imgui.InvisibleButton('##rcw_grip', { g, g });
    local hov, active = imgui.IsItemHovered(), imgui.IsItemActive();

    if active then
        if grip == nil then grip = { s = sc, w = math.max(1, (xy(imgui.GetWindowSize()))) }; end
        local dx, dy = xy(imgui.GetMouseDragDelta(0, 0));
        local d = (dx + dy) / 2;              -- diagonal: right / down = bigger
        local v = grip.s * (grip.w + d) / grip.w;
        v = math.floor(v * 20 + 0.5) / 20;   -- steps of 5%
        cfg.widget_scale = math.max(SCALE_MIN, math.min(SCALE_MAX, v));
    elseif grip then
        grip = nil;
        store.save();
    end
    if imgui.IsItemClicked(1) then cfg.widget_scale = 1; store.save(); end

    pcall(function()
        local c = (hov or active) and { 1, 1, 1, 0.75 } or { 0.85, 0.85, 0.85, 0.30 };
        imgui.GetWindowDrawList():AddTriangleFilled({ x + g, y }, { x + g, y + g }, { x, y + g }, vc.u32(c));
    end);
    if hov or active then
        imgui.SetTooltip(('Drag to resize  -  %d%%\nRight-click: back to 100%%'):format(math.floor(sc * 100 + 0.5)));
    end
end

--- A knight with a sword and shield, in the box at x, y (DICE_H square).
local function draw_knight(dl, x, y, tint, hov)
    local function P(px, py) return { x + W(px), y + W(py) }; end
    local line = vc.u32(hov and C.text or tint);
    local fill = vc.u32({ 0.09, 0.11, 0.15, 1 });
    local wash = vc.u32(vc.alpha(tint, hov and 0.30 or 0.18));
    local th = 1.5;
    -- sword, raised in the right hand (behind the body)
    dl:AddLine(P(23.5, 3), P(23.5, 15), line, math.max(2, W(2)));        -- blade
    dl:AddTriangleFilled(P(22.5, 3.5), P(24.5, 3.5), P(23.5, 1), line);  -- tip
    dl:AddLine(P(20.5, 15), P(26.5, 15), line, th);                      -- crossguard
    dl:AddLine(P(23.5, 15), P(23.5, 18.5), line, th);                    -- grip
    dl:AddLine(P(19, 13.5), P(23.5, 17), line, th);                      -- arm
    -- legs and body
    dl:AddLine(P(13, 22), P(12, 28.5), line, th);
    dl:AddLine(P(17, 22), P(18, 28.5), line, th);
    for _, c in ipairs({ fill, wash }) do dl:AddQuadFilled(P(11, 12), P(19, 12), P(18, 22.5), P(12, 22.5), c); end
    dl:AddQuad(P(11, 12), P(19, 12), P(18, 22.5), P(12, 22.5), line, th);
    -- helmet, with a visor slit and a plume
    dl:AddTriangleFilled(P(14, 2.5), P(17.5, 1.5), P(15.5, 4), line);
    dl:AddCircleFilled(P(15, 7.5), W(4.3), fill, 14);
    dl:AddCircleFilled(P(15, 7.5), W(4.3), wash, 14);
    dl:AddCircle(P(15, 7.5), W(4.3), line, 14, th);
    dl:AddLine(P(12.5, 7.5), P(17.5, 7.5), line, th);
    -- shield on the left arm, in front: a heater shield with a cross
    local a, b, c, d, e = P(3, 11.5), P(11.5, 11.5), P(11.5, 18), P(7.25, 24), P(3, 18);
    for _, col in ipairs({ fill, wash }) do
        dl:AddQuadFilled(a, b, c, e, col);
        dl:AddTriangleFilled(e, c, d, col);
    end
    for i, p in ipairs({ a, b, c, d, e }) do dl:AddLine(p, ({ b, c, d, e, a })[i], line, th); end
    dl:AddLine(P(7.25, 13.5), P(7.25, 21), line, th);
    dl:AddLine(P(4.5, 16), P(10, 16), line, th);
end

--- The knight button beside the dice: opens (or closes) the Raid Roles window.
local function knight()
    imgui.SameLine(0, W(2));
    local x, y = vc.screen_pos();
    local clicked = imgui.InvisibleButton('##rcw_knight', { W(DICE_H), W(DICE_H) });
    local hov = imgui.IsItemHovered();
    pcall(function()
        local dl = imgui.GetWindowDrawList();
        if hov then dl:AddRectFilled({ x, y }, { x + W(DICE_H), y + W(DICE_H) }, vc.u32({ 1, 1, 1, 0.07 }), W(5)); end
        draw_knight(dl, x, y, C.acc, hov);
    end);
    if hov then imgui.SetTooltip('Open Raid Roles\nRight-click for more'); end
    if clicked then widget.open_roles(); end
    if imgui.IsItemClicked(1) then imgui.OpenPopup('##rcw_menu'); end
end

local function body()
    local lx, ly = imgui.GetCursorPosX(), imgui.GetCursorPosY();
    dice();
    knight();
    if pops.cfg().widget_open then
        local hx = header();
        local total = rows(hx - lx + W(14) + W(STEP_W));
        local ex, ey = imgui.GetCursorPosX(), imgui.GetCursorPosY();
        stepper(lx + total - W(STEP_W), ly + (W(DICE_H) - W(24)) / 2);
        imgui.SetCursorPos({ ex, ey });
        scale_grip(total);
    end
    -- remember where the widget is (moved by dragging the dice or its background)
    local wx, wy = xy(imgui.GetWindowPos());
    local cfg = pops.cfg();
    if math.abs(wx - (cfg.widget_x or 0)) > 0.5 or math.abs(wy - (cfg.widget_y or 0)) > 0.5 then
        cfg.widget_x, cfg.widget_y = math.floor(wx + 0.5), math.floor(wy + 0.5);
        moved = true;
    end
    if moved and not imgui.IsMouseDown(0) then moved = false; store.save(); end
end

function widget.render()
    if store.me == nil then return; end
    local cfg = pops.cfg();
    if not cfg.widget_show then return; end
    sc = math.max(SCALE_MIN, math.min(SCALE_MAX, tonumber(cfg.widget_scale) or 1));

    local ncol, nvar = 0, 0;
    local function col(id, c) if id then imgui.PushStyleColor(id, c); ncol = ncol + 1; end end
    local function var(id, v) if id and pcall(imgui.PushStyleVar, id, v) then nvar = nvar + 1; end end
    local open = cfg.widget_open;
    col(ImGuiCol_WindowBg, open and C.bg or { 0, 0, 0, 0 });
    col(ImGuiCol_Border, open and C.line or { 0, 0, 0, 0 });
    col(ImGuiCol_PopupBg, C.side);
    col(ImGuiCol_Text, C.text);
    col(ImGuiCol_HeaderHovered, C.seg);
    var(ImGuiStyleVar_WindowRounding, W(8));
    var(ImGuiStyleVar_WindowPadding, open and { W(8), W(6) } or { W(2), W(2) });
    var(ImGuiStyleVar_ItemSpacing, { W(6), W(4) });
    var(ImGuiStyleVar_WindowMinSize, { 1, 1 });

    imgui.SetNextWindowPos({ tonumber(cfg.widget_x) or 40, tonumber(cfg.widget_y) or 300 }, ImGuiCond_FirstUseEver or 4);
    local flags = bit.bor(ImGuiWindowFlags_NoTitleBar or 0, ImGuiWindowFlags_NoResize or 0,
                          ImGuiWindowFlags_NoScrollbar or 0, ImGuiWindowFlags_NoScrollWithMouse or 0,
                          ImGuiWindowFlags_NoCollapse or 0, ImGuiWindowFlags_AlwaysAutoResize or 0,
                          ImGuiWindowFlags_NoSavedSettings or 0, ImGuiWindowFlags_NoFocusOnAppearing or 0,
                          ImGuiWindowFlags_NoNav or 0);
    if imgui.Begin('##raidroles_dice', OPEN, flags) then
        if vc.has_fonts() then
            vc.safe(vc.in_font, 'reg', 15 * sc, body);
        else
            pcall(imgui.SetWindowFontScale, sc);
            vc.safe(body);
        end
    end
    imgui.End();
    if nvar > 0 then imgui.PopStyleVar(nvar); end
    if ncol > 0 then imgui.PopStyleColor(ncol); end
end

function widget.set_shown(v)
    pops.cfg().widget_show = v and true or false;
    store.save();
end

function widget.toggle()
    widget.set_shown(not pops.cfg().widget_show);
    return pops.cfg().widget_show;
end

widget.open_main  = function () end;   -- set by raidroles.lua (opens the Pop Rolls page)
widget.open_roles = function () end;   -- set by raidroles.lua (opens / closes the Raid Roles window)
widget.open_prompt = function () end;  -- set by raidroles.lua (opens the raid check window: send my jobs)
widget.open_banner = function () end;  -- set by raidroles.lua (opens the assignment window)

return widget;
