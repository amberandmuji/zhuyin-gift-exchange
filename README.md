# 注音交換禮物 · Zhuyin Gift Exchange

A Christmas gift exchange for four friends. Each person writes the gift they want as zhuyin (注音) initials, such as ㄕㄐㄎ. A random draw then gives everyone someone else's hint, never their own, to guess and buy.

- **Play:** open `index.html` (or the GitHub Pages link) on any phone or computer. No sign-in.
- **Step 1:** enter your name, your 注音 hint and an optional extra hint (an on-screen 注音 keyboard is built in). Four gift boxes at the top fill in as people submit. You can edit or delete your own hint until the draw.
- **Step 2:** once four people have submitted, anyone can start the draw. Each person sees only the hint they drew. Hints lock after the draw.
- **Organizer tools:** enter the organizer code to see every pair, remove an entry, or clear the draw so it can be redone.

## How it works

The page is a single HTML file that talks to a Supabase project. The tables are locked with row-level security and no policies, so the browser can only call the functions in `supabase.sql`:

| Function | What it does |
| --- | --- |
| `room_state` | Names of who has submitted, your own entry, and after the draw, the hint you drew. Other people's hints are never sent. |
| `save_entry` / `delete_entry` | Add, edit or delete your own entry, identified by a random key kept in your browser. |
| `do_draw` | Draws once everyone is in: a random derangement, so nobody gets their own hint. |
| `admin_view` / `admin_reset` / `admin_remove` | Organizer tools, checked against the organizer code. |

Because your key lives in your browser, you can only edit your hint from the browser you submitted it from. The organizer can remove an entry if someone switches phones.

## Run your own

1. Create a Supabase project. In the SQL Editor, run `supabase.sql`, changing the room code and organizer code in its last line.
2. In `index.html`, set `SUPABASE_URL`, `SUPABASE_KEY` (the publishable key) and the default room near the bottom of the file.
3. Share the page, optionally with `?room=your-room-code` on the end to use another room.
