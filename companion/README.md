# ProfessionHub Discord board

Keeps your guild's board in one Discord channel up to date: **open crafting requests**, **guild bank needs**
(has / wants) and **who can craft what** (one message per profession). The messages are edited in place,
so the channel never fills up.

It reads ProfessionHub's saved data on the PC where it runs. The game writes that file on `/reload`,
logout and exit, so Discord shows the state of the last one. Run it on a PC whose player has ProfessionHub
and syncs with the guild (usually yours).

## Setup (once, about 5 minutes)

1. **Python 3.9 or newer** (python.org). No extra packages are needed.
2. **A webhook** in Discord (needs "Manage Webhooks" on the channel):
   - Create a channel, e.g. `#guild-board`. Best: members can read it but not write in it.
   - Channel settings → Integrations → Webhooks → New Webhook → name it "ProfessionHub" → **Copy Webhook URL**.
   - Keep the URL private: anyone who has it can post in that channel.
3. **Config:** copy `config.example.json` to `config.json` (same folder) and paste the URL into `webhook_url`.
   - `wow_dir`: your `_forever_` folder, if it's not the default.
   - `guild`: only needed if your characters are in more than one guild (e.g. `"My Guild"`).
   - `crafts`: `false` posts only the board, without the who-can-craft lists.
   - `interval`: how often (seconds) to check the saved file for changes.
4. In game: `/reload` once, so the file contains recipe and item names.

## Run

```
python professionhub_discord.py --dry-run   # print what it would post, send nothing
python professionhub_discord.py --once      # update Discord once
python professionhub_discord.py             # keep running: updates after every /reload, logout or exit
```

`state.json` (created next to the script) remembers which messages it posted, so later runs edit them.
Delete it to start over with fresh messages. `config.json` and `state.json` are private to your PC; don't share them.

## Run it hidden at every Windows login

```
powershell -ExecutionPolicy Bypass -File setup-autostart.ps1
```

Copies the script, `config.json` and `state.json` to `Documents\ProfessionHub Discord`, adds a shortcut to your
Startup folder that runs it with `pythonw` (no window), and starts it right away. It keeps retrying when Discord or
the network isn't reachable. What it does goes to `companion.log` in that folder. Run the same command again after
updating the script; `-Remove` stops it and takes it out of startup.
