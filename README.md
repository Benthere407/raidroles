# raidroles

Job sign-up and party assignment for alliance and party events, in Vanacore-style windows (vcmenu).

- **Members** save the jobs they are willing to play, best first, once per character. When a leader runs a raid
  check they confirm (or auto-send) them, and their party and job pop up when assignments are posted.
- **Leaders** pick a fight (a saved composition of up to 3 parties x 6 slots), see who has and has not registered,
  let the addon auto-assign (or place people by hand), and post the result to chat and by tell.

    /addon load raidroles
    /roles            open the window      (/rr, /raid and /raidroles work too)

## Members

1. **My Jobs**: click your main jobs; the order you click them in is your preference (Up/Down to change it).
   For each job in **Your Order**, rate your gear (**BIS**, **GOOD**, **TEMU**) and click its subjob button to pick
   up to **5 subjobs** you can use on that job (clicking the job's drop-down opens them too; **Clear all** empties them).
   **Job set** (top of the page): type a name and **Save** to keep this whole setup; load one back from the drop-down.
   **Main / alt**: type your other character (your main, or your alt). It goes with your jobs, and the leader's
   auto-assign puts the two of you in the **same party**, each on the job that suits it best by your preferences
   and gear (setting it on one character is enough). It only splits you when no party has room for both of you.
2. When a leader runs a raid check, a small window shows your saved jobs: **Send these** or **Edit my jobs**.
   Settings can make this automatic, or ignore checks.
3. When you join an alliance, the same window asks you to check your jobs are still right (not when you only zoned,
   and not if you sent your jobs or got an assignment in the last 3 hours). Settings > "On joining an alliance, ask
   me to check my jobs" turns it off.
   **Send to** picks who gets them: the leader is filled in, or type a name, or **Pick from party** to choose anyone
   in your party or alliance. The button then reads **Looks good - send to Name**.
   After sending, the window shows each tell going out, then waits for the leader's addon to confirm it got them
   all: **Confirmed: Name got all 4 tells**. If some were lost it sends them all once more by itself; if the
   leader was offline, or never answers (raid board closed, or Raid Roles older than 1.4.0), it says so, with
   **Send again**. My Jobs shows the result too.
   Open this window yourself any time: **Send my jobs...** in the sidebar (under My Assignment), `/roles confirm`,
   or right-click the dice or the knight.
4. Your assignment pops up (Party 2 - WAR/SAM, Standby #2 or Outside Heal) and warns if you are on a different job
   or subjob. **My Assignment** lists every party, then Standby, Unassigned and Outside Heal. **Got it** tells the leader
   you are ready and shows **Confirmed**; the pop-up stays open until you click **Close**. **My Assignment** shows the whole raid. Open the pop-up yourself with **Assignment pop-up** in the
   sidebar, `/roles me`, or right-click the dice or the knight.
   Once you send your jobs, an older assignment is not shown any more: the pop-up and My Assignment say
   **Standby for Party and Role Assignment** (and how your tells are going) until the leader posts.

## Leaders

1. **Fights**: saved compositions. Slots take a job and subjob (PLD/WAR), or a role (Tank, Healer, Support, Melee,
   Ranged, Nuker, Any) with or without a subjob. Four ship with the addon: Standard Melee, Magic MB, Ranged MB and
   Hybrid Ranged/MB Alliance (added once; delete or change them freely). Under the parties, **Add party** (up to 3)
   and **Remove last party**, then the fight's own **Standby**, **Outside Heal** and **Outside Add** slots: change
   any of them and the fight brings them to the board; **Defaults** puts them back (then using the fight keeps the
   board's own). The list scrolls, so keep as many as you like. Each fight has a **Comments** box (strategy, gear, who
   pulls) saved with it and shown on the Raid Board. Fights are shared by all your characters.
   Tick **Favorite** next to a fight's name to give it its own **Start** button on the Raid Board. With no raid
   running, the Raid Board has a drop-down of every fight (favorites marked *) and **Start raid**, then the favorites.
   Starting a raid does not sign you up: like everyone, you confirm your jobs when the raid check goes out (it
   opens your own prompt; Settings can answer it for you), get your assignment when you post, and click **Got it**
   (your row on the board then shows Confirmed).
2. **Raid Board**: start a raid with a fight, then **Raid check ALL**. **Raid check: Not Received / Not Confirmed**
   asks only who is missing: before the post, alliance members who have not sent their jobs; after it, whoever did
   not get their assignment (offline or zoning) or has not confirmed it (tells it again). Auto assign refills the board as answers come in;
   Manual lets you place each member (click a member slot: people who can play it are listed first, by preference).
   Auto-fill prefers better gear (BIS, then GOOD, then TEMU), then the member's own preference, and only gives a
   slot to someone without its subjob when nobody else fits (that subjob is outlined in red). Click a slot's subjob
   to change it. Lock a slot so auto-fill leaves it. Each slot shows the member's current job/subjob
   and alliance party.
3. The board shows two sections per row: Party 1 | Party 2, Party 3 | **Outside Heal**, **Standby** | **Outside Add**
   (standby holds 6, in order). Click a section's title (**PARTY 1 ... v**, **STANDBY v**, ...) to swap it with any
   other party, Standby, Outside Heal or Outside Add: pick Party 3 there and the BLM party becomes Party 1, its slot
   jobs, members, locks and party leader moving with it. Each place stays what it is (Standby is still standby).
   Outside Heal is for healers
   outside the alliance (2 Healer slots by default, filled after the parties). **Outside Add** is a group of 6 outside
   the alliance: its slots start unused, so pick a job for each slot you want filled. Auto-fill goes parties, outside
   heal, outside add, then standby, and members placed there are told "Outside Add". A member's name is green when they
   are in the alliance on the right job, red on the wrong one; hover it for details. The board always shows **3 parties**, then **Standby**: a party of 6 slots (Any job by default) filled after the
   parties, posted with the assignments, and each standby member is told their number and job. Under it,
   **Unassigned Role** lists everyone registered with no slot: send them **To standby** or **Sit out**.
4. **Roll Call**: everyone registered or in the alliance: who registered (addon, tell, by hand) and who has not.
   **Nudge** tells the ones who have not. Sit someone out, add someone by hand, or re-send an assignment.
   Linked main / alt characters show **&** by the name; pick someone and use **Same party as** to link them
   yourself (for players without the addon), or empty it and **Set** to unlink. If the board has linked
   characters in different parties, a gold **Main / alt split** box on the Raid Board says who and where.
   **Send to** (beside **Roll call**) picks where the raid check goes: any one or more of **Party/Alliance**,
   **Linkshell**, **Linkshell 2** and **Tell list** (click each to turn it on or off; the ones on show a **+**).
   Each channel gets one line, and the tell list a tell to each checked name on it (one every 2.5 s). The tells are not
   shown in chat: just **Raid check tells sending**, then, when the list is done, **all N tells received**, or who
   did not get theirs (offline or zoning). Those are sent once more after the list, and the last line says
   who still did not get it. With Tell list on, Roll Call shows which saved list is in use (click it to pick
   another), how many names are checked, and **+ Tell list**, which opens **Tell Lists** (also in the sidebar under
   Roll Call). There: keep as many names as you like, each with a check box (only checked names are told); add
   several names at once, **+ Alliance** or **+ Saved sign-ups**; search; **Check all / Uncheck all** (or just the
   names shown when searching), **Check alliance** (only who is in your alliance now), **Remove unchecked**, **Clear**.
   Save lists by name: **New list**, **Save as copy** (with its check marks), **Rename**, **Delete list**. Lists are
   saved per character; the single list from before becomes **My list**, everyone checked.
   Assignments go where Raid Board picks (beside Post assignments).
   **Saved Sign-ups** at the bottom keeps everyone who has ever sent you their jobs, newest first, across raids.
   A new sign-up from someone replaces their old one and moves them to the top (green **NEW** for 5 minutes).
   People in the current raid show **in this raid**; anyone else has **Add to raid** to bring them in without
   signing up again. **Forget** deletes one.
5. **Post assignments**: one line per party in chat, plus a tell to each member (Settings: no-addon only,
   everyone, or off). The buttons beside it pick where it goes: any one or more of **Party/Alliance**, **Linkshell**,
   **Linkshell 2** (every line goes to each) and **Tells**. With **Tells** on, everyone with a slot is told their
   assignment; **Tells** alone posts nothing in chat (members then see only their own party, not the whole raid).
   The assignment and party leader tells are not shown in your chat either: **Assignment tells sending**, then
   **all N received**, or who did not get theirs; those are sent once more after the rest, and the last line says
   who still did not get it (they also show **Not received** on the board).
   After the post, a box beside the raid check buttons says **Posted: no changes since**, or turns red with
   **Changed since posted: N** when the board changed (someone moved, a new job or subjob, taken off, a new party
   leader; hover it for the list). **Post changes** then tells only those people their new assignment (someone
   taken off is told so), re-sends the party leader tells of the parties that changed, and (since 1.4.3) sends
   just the changed parties to the post's channels again, so every member's copy of the whole board and each party
   leader's invite list match the board.
   **Post assignments** still sends the whole board. **Roll call** (Roll Call), **Raid check ALL** and **Post assignments**
   first open a small window showing where it goes and who gets a tell (names, and about how long the tells take):
   **Send** or **Cancel**. (`/roles check` and `/roles post` send straight away.)
6. **Party leaders**: the small box before a slot number on the Raid Board makes that member the party leader (one
   per party, outside heal and outside add; not standby). When you post, the leader gets a tell listing who to
   invite, and everyone else in that party gets a tell that the leader will invite them. Their assignment pop-up
   and My Assignment show it too: the leader sees everyone to invite with their job, the others see who their
   party leader is (or that none was picked).
   The party leader gets an **Invite** button by each name and **Invite all** (`/pcmd add`, one every couple of
   seconds); anyone already in their party shows **in your party** instead. Someone in another party of the
   alliance gets **Ask to leave** (a tell asking them to drop their party), and **Invite all** sends them that tell.
   Anyone outside the alliance is looked up quietly on the game's search server (what `/sea` shows, with no chat
   line or window; about once a minute while the list is open): their row says **in a party**, **leads a party**,
   **online, no party** or **offline**. **Invite** and **Invite all** check again first: anyone in a party gets the
   leave-party tell instead, offline players are skipped, the rest are invited (if the look-up fails, they are
   invited anyway). `/roles sea <name>` shows one look-up in chat. The mark follows the person; it clears if they leave that party.
7. **Lineups**: once the board is how you want it, **Lineups** (top right of the Raid Board) > **Save board** keeps
   it with the fight (name it, or leave it empty for today's date): the parties and their slot jobs, and who plays
   what. Another night, start that fight and **Load** a lineup: everyone goes back in their slot and job, locked
   (auto-assign leaves them). People not signed up yet are signed up with the jobs they had then (a raid check
   updates them); **Signed-up only** places just the people already signed up and leaves the other slots open.
   Saving with the same name replaces that lineup; **x** deletes one. Lineups live in `fights.json`, so every
   character on this PC sees them; the fight must be saved on Fights.
8. **Ending a raid**: **End raid** on the Raid Board asks **End and tell members** (each signed-up member gets a
   tell that clears their assignment pop-up, My Assignment and raid check) or **End quietly** (only your side).
   Either way your own assignment of that raid goes too. `/roles end` tells the members (with no raid running, it
   clears your saved assignment instead). An assignment left over from an old raid has a **Clear** button on My Assignment.

## Zerg (leader)

**Zerg** in the sidebar plans 3 bards and 3 corsairs who rotate through the parties:

- Pick who plays **BRD 1-3** and **COR 1-3** (people signed up with that job are listed first, or type a name).
- Each bard gets **2 songs** and each corsair **2 rolls** from drop-downs. The default is BRD 1 Minuet x2, BRD 2
  Madrigal x2, BRD 3 March x2; **Reset songs and rolls** puts those back.
- Bard n and corsair n are **team n**. Every team starts in party 1, sings / rolls, drops, joins party 2, then
  party 3, and then **stays** or **leaves** (a switch per person).
- **Rotation** shows who is in which party at each step; **Party leaders** shows the invite order: keep 2 spots
  open and invite team 1, then 2, then 3, each when the team before it drops.
- **Post zerg plan** puts it in chat and tells each bard and corsair their part (Settings); **Tell** re-sends one.
  Members with the addon see their part, and the whole plan, at the top of **My Assignment**.

## Pop Rolls (leader)

**Pop Rolls** in the sidebar (or `/pops`) runs a `/random` roll call and turns it into a pop order:

- **Start rolls** posts *"Start your rolls! You have 60 seconds."* and records every `Dice roll! Name rolls 523!`.
  The page counts down 60, 59, 58 ... with **Stop** (end now, keep the rolls) and **Cancel** (keep the old order)
  beside it, and posts "30 / 10 seconds left".
- The rolls become the **pop order**, highest first (a tie goes to whoever rolled first). If nobody rolled, the old
  order stays.
- **Pops each** (− / +) is how many pops everyone gets. The order goes round: whoever has the fewest pops is up next,
  top of the order first, until everyone has that many. The **Pops** column has − / + for anyone's count.
- **Call up** posts `Up to pop (#2 of 8): Name - on deck: Name`; **Next** gives them a pop and posts the next person;
  **Back** takes that pop back.
- **Add someone** (roll and spot optional), the arrows move people, **x** removes them; **Post order**,
  **Sort by roll**, **Reset pops**, **Clear**.
- **Pop History** keeps the last 25 roll calls (use one again, or post it); each is also written to
  `config/addons/raidroles/pop_history.txt`.
- Settings > **POP ROLLS**: its own channel (Party/Alliance, Linkshell, Linkshell 2, Say, Shout), how long rolls
  stay open, pops each, the countdown, first roll only, post the order when rolls close, and the messages.
  Lines go out through the same queue as the rest of the addon (the delay and resend in Settings).

**The dice widget**: two small dice float on screen (Settings > POP ROLLS, or `/pops dice`, to show / hide them).

- **Click** the dice to show or hide the pop order under them (#, name, roll, pops). The person up next has the
  accent bar.
- In the list, as on the Pop Rolls page: **−** / **+** change someone's pops, the **arrows** move them up or down,
  and **x** removes them (while rolls are open, only x).
- While rolls are open the dice turn gold and tumble, and the list shows the live rolls with the seconds left.
- The **knight** (sword and shield) beside the dice opens or closes the Raid Roles window. Right-click either one
  for the menu, which also opens **Send my jobs** (the raid check window) and **My assignment** (the assignment
  window).
- **Drag** the dice to move the widget; it remembers where it was.
- **Right-click** the dice: Open Pop Rolls, Start / Stop / Cancel rolls, Call up, Next, Back, Post order, Hide the dice.
- **Size**: the **< 100% >** box at the top (steps of 5%) or the **triangle** in the bottom-right corner to drag,
  60% to 200%; right-click the triangle for 100%.

Pop Rolls is local to the leader: it is plain chat, not part of the `[RR:...]` messages, so members need nothing.

## How the addon talks

Everything goes through ordinary chat, so it needs no server support and works for players without the addon.

| From | To | How |
|---|---|---|
| Leader | everyone | `[RR:ZRG]` zerg plan, `[RR:POLL:...]` raid check, `[RR:POST]` + `[RR:ASG]` per party + `[RR:SBY]` standby: in party/alliance chat, linkshell or linkshell 2 (Settings) |
| Member | leader | `[RR:REG]` jobs (and, since 1.4.1, your main / alt), `[RR:ACK]` ready: by tell (hidden from the chat log) |
| Leader | member | `[RR:END]` the raid is over: clear its assignment (1.4.0), `[RR:OUT]` you were taken off the board after the post (1.4.0), `[RR:GOT]` how many of their `[RR:REG]` tells arrived (1.4.0), `[RR:LDR]` who leads their party and who to invite (1.4.0), `[RR:YOU]` their assignment, `[RR:STB]` their standby number, and nudges: by tell |
| No-addon player | leader | `!rr WHM.B/SCH/RDM BLM.G/WHM` to sign up (.B .G .T = BIS GOOD TEMU, subjobs after slashes), `!rr` for their assignment, `!rr help` for the format (the leader's addon answers by tell: a chat bot). All of these also work in party chat. |

Settings > **DEBUG** > *Show every tell and chat line* (off by default) hides nothing: every protocol tell, its echo
and the game's "tell not received" lines show in chat. The addon still reads them as usual.

Party chat reaches the whole alliance once it is formed; before that, use a linkshell everyone shares. Lines are
sent one every 2.5 s (Settings, 1.5 s at least): the game refuses chat sent faster ("...A command error
occurred.") and the addon sends a refused line again. Posting a full raid with tells takes about 1-2 minutes.
Tells longer than 128 characters are cut off, so the addon's lines stay under 120.

Warnings for the leader: posting to party chat while not in a party (reaches nobody) or not yet in an alliance
(reaches only your party); and a member who was offline or zoning when told shows "Not received" on the
Raid Board.

## Mixed versions

Everyone does not need the same copy. Older and newer copies work together in both directions (an old leader
with new members, or the other way round): the addon ignores message types and extra fields it does not know,
and a line it cannot read is skipped instead of stopping it. Members send their version with their sign-up and
confirmation, and the leader's Roll Call shows it, with anyone on an older copy in gold. Copies from before
1.1.0 send no version, so they show as 1.0.0. The rules that keep new changes compatible are written at the
top of `raid.lua`.

## Commands

    /roles jobs WHM.B/SCH/RDM BLM/WHM   your jobs (best first), gear and subjobs
    /roles reply                 answer the last raid check
    /roles confirm               open the raid check window (send your jobs to a leader)
    /roles me                    your assignment (opens its window)
    /roles fight <name>          leader: start (or switch) the raid to a saved fight
    /roles check | auto | post | nudge | end
    /roles add <name> WHM.B/SCH ...   leader: register someone by hand
    /roles board | roll
    /roles sea <name>            look a player up on the search server (online, in a party)

    /pops  (or /roles pops)       open Pop Rolls
    /pops start [sec] | stop | cancel
    /pops call | next | back      who is up | give a pop and call next | undo
    /pops post [p|l|l2|s|sh]      post the pop order
    /pops each <n>                pops each person gets
    /pops count <name> <n>        set someone's pop count
    /pops add <name> [roll] [spot] | remove <name> | move <name> <spot>
    /pops sort | reset | clear | history
    /pops dice [show|hide|open|close]   the dice widget (open / close = its list)

Saved in `config/addons/raidroles/`: `fights.json` (shared) and `<Character>.json` (jobs, settings, raid, pop rolls).
