# FrogTV test link: Claude tests apps on Mitchell's live box

Asked by Mitchell on 19 Dec 2026: "create a way for you to test the apps for me directly on the live box".

Any Claude cloud thread in this project can now look at the screen of Mitchell's box (Ugoos AM6B+, CoreELEC 21 /
Kodi 21), press buttons, read logs, run shell commands and install test builds, without Mitchell pasting anything.

```
Claude (cloud)  --signed job-->  relay (Mitchell's Cloudflare)  <--asks for work every 10 s--  box (add-on)
```

* **Box:** add-on `service.frogtv.testlink` (name "Claude test link"). Its agent runs outside the player as the system
  service `frogtv-testlink.service`, asks the relay for work (every 10 s when idle, held open while busy), checks each
  job's RSA-3072 signature (key `keys/testlink-signing-key.pem`, public half in the add-on's `resources/link.json`),
  runs it and sends the answer back. Nothing at home is opened to the internet.
* **Relay:** Cloudflare Worker `frogtv-testlink` + one Durable Object (`relay/src/index.js`),
  `https://frogtv-testlink.frogtv.workers.dev`. Claude's side needs `keys/relay-token.txt` (Worker secret
  `CLAUDE_TOKEN`); a box registers itself (id + secret) only while Claude has pairing open. Jobs and answers are
  deleted after an hour.
* **Claude's side:** `frogtv-testlink.py` (this folder). Keys stay in `keys/` here: never in a repository or a message.
* **Claude connector (MCP), since 20 Dec:** `https://frogtv-box.frogtv.workers.dev/mcp` lets Mitchell's own Claude apps
  (claude.ai chats on web, desktop and phone, and Claude Code on his laptop) use the box with the same rules. See
  "Claude connector" below.

## Using it from a thread

```
python3 /mnt/project-files/frogtv/testlink/frogtv-testlink.py hello      # is the box there, what is on screen
python3 .../frogtv-testlink.py status                                    # versions, playback, sound, network
python3 .../frogtv-testlink.py shot -o /tmp/box.png                      # screenshot, then look at it
python3 .../frogtv-testlink.py press down down ok                        # buttons (see --help for names)
python3 .../frogtv-testlink.py builtin 'ActivateWindow(Videos,plugin://plugin.video.youtube/,return)'  # any built-in
python3 .../frogtv-testlink.py log --grep frogflix --lines 200           # kodi.log, or --source journal|dmesg|agent
python3 .../frogtv-testlink.py sh 'ls /storage/.kodi/addons' --readonly  # shell as root (--readonly = only looks)
python3 .../frogtv-testlink.py install plugin.video.frogflix-0.1.7.zip  # install a test build, like the player would
python3 .../frogtv-testlink.py end                                       # finish: sound and screen saver back
```

The first job after a quiet spell takes up to 10 s to be picked up; after that answers come within a second or two.

**Say what you are doing (0.1.5+):** while a session is on, the TV shows a small banner at the top right, "Claude is
testing · <what>". Give it a few plain words once per task, and your thread's title for the box's log:

```
export FROGTV_TESTLINK_DOING="Checking the YouTube seek bar"            # or --doing "..." on each command
export FROGTV_TESTLINK_WHO="Redesign the video player controls"         # or --who "..."; goes in the agent log
```

Without `--doing` the banner names the kind of job ("Pressing buttons", "Opening a screen", "Installing FrogTV
0.3.2"). Keep the words the same across a series of jobs: each new text costs the player a script start (~65 ms on
the cloud player). For a clean screenshot without the banner, `end` the session first (shot is a looking job).

## Rules the box enforces (guard)

* **Looking is always fine:** hello, status, shot, log, get, `rpc` Get* methods and `sh --readonly`, at any hour.
* **One thread at a time:** before driving, write `box-claim.json` next to the tool (`{"thread": "<title>",
  "until": <unix time, 30 min at most>, "what": "..."}`), wait while another thread's claim is live, delete yours
  after. Look at the file again right before you write it. The tool prints a note when a driving job runs under
  another thread's live claim (it compares the claim's thread with `--who`).
* **Driving the screen** (press, text, builtin, other rpc, sh, install, restart-kodi) starts a *test session* and is
  refused while: quiet hours (23-8, box clock), something plays that Claude did not start, a program outside the
  player makes sound (Spotify Connect, game streaming), or someone pressed a button in the last 2 minutes.
* **During a session** the player's own volume goes to 0 and audio passthrough is off (the player's volume does not
  touch Dolby/DTS bitstreams to the Denon). Sound settings, volume and mute jobs are refused. Every 4 s the link puts
  the volume back to 0 if a player start (or Kodi finding the Denon, which sets full volume) raised it.
* **Never mute Mitchell's box (0.1.5, after 20 Dec 22:37-22:56 CST without sound).** The box is plugged into a Denon
  AVR (EDID "DENON-AVR") that takes the volume over HDMI-CEC. On such a box Kodi's mute (`Application.SetMute`, the
  `Mute` built-in, action `mute`, `kodi-send --action=Mute`, the remote's Mute key) is a Mute key sent to the Denon,
  a toggle Kodi only guesses the state of, and a mute done in the seconds after a player start, before Kodi has found
  the Denon, mutes the player's audio engine where no later unmute reaches it: only a player restart clears it. Link
  0.1.4 muted; another thread's `restart-kodi` mid-session left the player silent until Mitchell restarted the box.
  `Application.SetVolume` with a number only changes the player's own level and never goes over CEC.
* **The owner wins:** any button by someone else ends the session at once (sound back) and Claude waits 5 minutes.
* A session ends 5 minutes after Claude's last job, or with `end`: playback Claude started is stopped, sound and the
  screen saver go back as they were (a saver still on is left alone, see below). What it changed is saved first, so
  a crash or power cut puts it back too.
* `--force` skips the waiting rules and `--sound-ok` leaves the sound alone: only when Mitchell said so in the thread,
  for that test. Never play sound he has not agreed to (his rule after a loud test tone).
* **A frozen player gives the box back by itself (0.1.5, after 20 Dec 22:15 CST):** switching Jellyfin/Emby off
  through JSON-RPC deadlocked the player; the session could not put the sound back and the remote did nothing until
  Mitchell rebooted. Now, while a session is on, a player silent for 90 s is restarted (`systemctl restart kodi`, at
  most once per 30 minutes; a `restart-kodi` by Claude does not count), the session ends and the sound comes back.
  Meanwhile driving jobs are refused `player-unreachable: ...`, and after an `end` the player could not take,
  `session-ending: ...` (the ticker finishes the end as soon as it answers). Never switch a busy service add-on off
  through JSON-RPC on his box.
* **What a frozen player was waiting for (agent 0.1.9):** on 22 Dec
  at 20:04 CST the player froze during a session, for 129 s until rule 7 had restarted it. Its log holds no line
  from that time and the restart wiped out the rest; the only clue was a look taken by chance (the main thread used
  no processor time at all while every other thread ran as usual: a wait, not a loop). `tl/frozen.py` writes that
  down before rule 7's restart. The kernel names the call every thread sits in (`/proc/<pid>/task/<tid>/syscall`);
  a wait for a lock names the lock, and the lock (a pthread mutex) the thread that holds it; a wait for a thread's
  end names that thread. The chain from the main thread goes to `frozen-<time>.txt` in the link's folder (the
  newest 5 are kept) and as one line to the agent log, for example "the frozen player: the main thread waits for a
  lock that thread 4458 (LanguageInvoker) holds, which waits in poll". A chain that comes back to itself is a
  deadlock; a main thread that uses a core is in a loop. Each thread of the chain comes with the last line it wrote
  to the player's log (which add-on it is), without the player's download lines, addresses and passwords. It only
  reads (12 bytes of the player's memory per lock wait, none on a healthy player), gets 5 s at most, and no error of
  its own can hold the restart. A wait on a condition or an event names nobody: the kernel does not know who would
  send it. Checked on a program that deadlocks on purpose (`tests/stuck.c`) and, as a look-only job, on the box's
  healthy player ("the main thread sleeps on a timer (the usual pause of a loop)", 126 threads, every call named).
  **By hand, now:** `devtools/testlink/tools/why-frozen.sh` from a cloud session sends the same report as a look-only
  job. Run it the moment the player stops answering and before anything restarts it (during a session there are
  about 60 s left), and for a freeze outside a session, where nothing restarts the player.
* **A forced session never stops the owner's video (0.1.5):** playback that was on when the session began is the
  owner's until it stops; only what plays after that is Claude's and stopped at the end.
* **A stuck player cannot freeze the link (0.1.3, after the 20 Dec wedge):** every player call has an overall
  deadline (the player's JSON-RPC port answers one request at a time for every client, and its status updates keep
  coming while a request hangs, which kept 0.1.2 waiting for 22 minutes). Jobs run in a queue that never holds up the
  polling; a job that runs past its limit (120 s; `sh`/`rpc` their time-out + 60/30 s; install/fetch 900 s) is
  answered `stuck: ...` and the agent restarts itself once nothing else runs (systemd brings it back in 5 s). When the
  player does not answer at the start of a session, the session starts without the sound-off and the sound goes off
  as soon as the player answers (`hello` shows `sound_off_waiting_for_player`); after `restart-kodi` the sound goes off
  again. Jobs waiting during a restart are answered `restarting: ...` (send them again).
* **Never read the screen memory during video (0.1.4, cause of the 20 Dec freezes):** on this box's kernel, reading
  `/dev/fb0` while a video starts (the TV mode switch, "detect vout mode change" in dmesg) crashes the screen driver
  (kernel Oops in `osd_read`); the kernel killed the reading job three times on 20 Dec at 20:30-20:33 CST and the
  leaked job slots wedged 0.1.2. 0.1.2/0.1.3 fell back to the screen memory when the player's screenshot took over
  15 s (a video starting). 0.1.4: `shot` is always the player's own screenshot (1920x1080, safe during playback; a
  playing video may show black) and never falls back; `shot --fb` is only for a player that does not answer
  and is refused (`fb-unsafe`) while the decoder or a video frame is in use, a player is active, or within 20 s of a
  TV mode switch; the read runs in a child process. The player writes the PNG from a background job (no `sync`),
  so the screen does not stall while it is compressed.

## Talking to the player: never a TCP connection per call (0.1.6)

* **Why (20 Dec 2026, 03:23 and 03:24 CST):** the player on Mitchell's box crashed twice with a segmentation fault in
  `JSONRPC::CTCPServer::Announce` (crash logs `/storage/.kodi/temp/kodi_crashlog_20261220032334.log`, `..._032443.log`).
  Kodi's TCP JSON-RPC server (port 9090) keeps one list of its clients; its own thread adds to it on every connect and
  deletes from it on every disconnect, while the announcement thread walks the same list without a lock to send each
  notice (Kodi 21 `xbmc/network/TCPServer.cpp`, `Process` against `Announce`). A client that comes or goes while a
  notice goes out is freed in the middle of that walk. Link 0.1.5 opened and closed a connection for every call
  (several a second in a session), and its own calls make notices (`Application.SetVolume` at a session start, the
  screen saver waking): the trigger was a `press wake` from the screen saver; the second crash came while the
  session end was retried during the player's start.
* **0.1.6:** calls go to the web server's JSON-RPC (`http://127.0.0.1:<port>/jsonrpc`; port, user name and password
  read from `guisettings.xml` on the box, re-read when it changes; on on Mitchell's box). Web server callers are never
  on that list and get no notices, and with no TCP client the announcement thread does not walk it at all. Without the
  web server (or when it refuses the password; tried again after 60 s), one TCP connection is opened once and kept for
  the agent's life, notices switched off for it (`JSONRPC.SetConfiguration`); a reply that comes after its caller
  gave up is skipped by its id, so a slow player never makes it close the connection. `hello` shows
  `player_channel` (`web` or `tcp`), the agent log says which one it uses.
* `alive()` (is the player there) now waits for the player's main thread (`XBMC.GetInfoLabels`): over the web server
  a `JSONRPC.Ping` is answered even while the screen is frozen, which would hide a frozen player from rule 7.
* **Checked on the cloud test player (Kodi 20.5, the same code):** with a stream of notices and one listener kept
  connected, the 0.1.5 way (callers opening a connection per call) crashed the player 3 times out of 3, after 1.8,
  6.8 and 2.6 s, with the same backtrace as the box (thread "Announce", `CTCPServer::Announce` <- `DoAnnounce` <-
  `Process`). The same load through the web server (44,783 calls, 316,317 notices) and through the kept-open
  connection (15,044 calls, 282,978 notices) ran 150 s each without a crash. A whole session (sound 72 -> 0 -> 72,
  banner, screenshot, end) opened no player TCP connection. Per call: web server 0.2 ms median, kept connection
  0.06 ms, 0.1.5's way 0.08 ms; no more "JSONRPC Server: New connection added / Disconnection detected" log lines
  (two per call before, several a second in a session).
* **Other tools on the box:** do the same. Never open and close 9090 per call in a loop on Mitchell's box (a probe,
  a `kodi-send`-style script polling JSON-RPC); use the web server, or one kept-open connection
  (`devtools/perf/probe.py` already keeps one open). A desktop Kodi started from a shell (not systemd) also dies of
  SIGPIPE when it writes a notice to a client that just left; systemd ignores SIGPIPE for kodi.service on the box.

## Built-in functions: queued, never waited for (0.1.8)

* **Why (22 Dec 2026, 8:00-8:06 PM CST, found by the thread "Redesign the video player controls"):**
  `builtin "PlayMedia(plugin://...)"` left a spinner on Mitchell's TV for 5 minutes, and the same job under the
  screen saver froze the player until the link's safety net restarted it. The helper inside the player (`default.py`)
  ran the function with `xbmc.executebuiltin(function, True)`. With wait, Kodi (20 and 21, `ModuleXbmc.cpp`: `SendMsg`
  with no `DelayedCallGuard`) keeps Python's lock while the main thread runs the function, so no other script on the
  box runs: no plug-in, no service, not the screen saver. A function that needs one never ends. PlayMedia of a
  plug-in waits for the plug-in under a spinner. Under the saver PlayMedia first wakes it (`PlayerBuiltins.cpp`),
  the saver's script cannot close, and Kodi's own alarm stops that script 15 s later from the main thread, which then
  waits for the lock for ever: a frozen player.
* **0.1.8:** the helper calls `xbmc.executebuiltin(function)`: the function is queued and the helper ends at once,
  like a button of the skin. `PlayMedia(plugin://...)`, `ActivateWindow(Videos,plugin://...)` and the like work
  through `builtin` again. Nothing else in the helper waits with the lock held.
* **The screen saver and built-ins:** a wake turns the owner's TV on (HDMI-CEC). A function that leaves the saver alone
  (`RunScript`, `RunPlugin`, `Action(back,13001)`, `SetProperty`, `Dialog.Close` ...) runs under it and wakes nothing,
  as before. A function that ends the saver itself (`ActivateWindow`, `ReplaceWindow`, `PlayMedia`, `QueueMedia`,
  `PlayerControl`, `Action(x)` without a window) is now run after a wake, as a press is: under the saver it was lost
  ("Activate of window refused because there are active modal dialogs": the saver is a dialog; a plain action only
  wakes). `--wake` / `--no-wake` (job argument `wake`) overrule either way; the answer says `woke_screen_saver`.
* **Mute is refused, whatever the flags** (`mute-unsafe`): `Mute`, `Action(mute)`, `press mute`,
  `Application.SetMute`, `Input.ExecuteAction mute`. Until 0.1.7 `--sound-ok` let them through, and
  `Action(volumeup)` or `Input.ExecuteAction volumeup` slipped past the sound lock without it; those now need
  `--sound-ok` like the volume keys. (A shell job can still do anything: that rule stays with the caller.)
* **Checked on the cloud player (Kodi 20.5):** 0.1.7 reproduced both failures (spinner for as long as it was left,
  the plug-in never ran; under the saver the main thread stopped answering 15-23 s after the job). 0.1.8: the plug-in
  video plays 0.41 s after the job is sent (median of 5, 0.38-0.69), under the saver 1.4 s (the saver wakes, the
  video goes full screen), a plug-in folder opens 1.8 s after the job (1 s of it the wake), `RunScript` under the
  saver wakes nothing, and `end` puts the saver back.

## The screen saver at the end of a session (0.1.7)

* **Why (20 Dec 2026, ~15:05 UTC, found by the thread "Request movies and shows in Frogflix"):** 0.1.6 ended every
  session that began under the screen saver with the `ActivateScreensaver` built-in. On Kodi 21 that call starts a
  Python screen saver and also stops one that still runs (`ApplicationPowerHandling.cpp`, `ActivateScreenSaver`:
  `if (!CScriptInvocationManager::Stop(libPath)) ExecuteAsync(...)`), and Kodi then counts the saver as on with
  nothing on the screen: a still Home screen lit on his OLED TV until someone presses a button. A session that only
  looks and sends built-ins (they do not wake the saver) hit it every time. Kodi 20 (the cloud player) hides it: it
  dims instead while any dialog is open, and the saver is one.
* **0.1.7:** the call is only made when no saver is on the screen. FrogTV's saver is looked for by its window
  (`Window.IsActive(frogtv-saver.xml)`): left alone while it is up or comes up within 3 s; started when a press or
  playback woke it during the session (after waiting the rest of 3 s from Claude's last job, because a woken saver
  needs a moment to finish and the call would stop it instead), or when Kodi counts it as on but its window is gone
  (a Back sent straight to the saver window closes it under Kodi's feet). If Kodi counts it as on after the call but
  no window comes in 6 s, the call met a saver that was still finishing, and it is made once more. Never when a
  button woke the saver meanwhile or someone pressed one since Claude's last: the owner is using the box. Kodi's own
  Dim/Black and other Python savers: only when Kodi counts the saver as off. `hello`/`status` show
  `frogtv_saver_shown`: `screen_saver` true with it false is the stuck state.
* **Checked on the cloud player (Kodi 20.5, FrogTV saver 0.1.3):** saver still on: `end` 0.21 s, saver untouched (log
  "the screen saver is still on: left alone"); woken by a press, `end` right after: saver back 3.1 s after `end`
  (one call); its window closed with `Action(back,13000)` (the stuck state): back 3.7 s after `end`. The saver window
  shows 0.1-0.3 s after the call there.
* **Checked on Mitchell's box (Kodi 21, 20 Dec 15:46 UTC, no button pressed, TV never woken):** a session of
  built-ins under the saver, then `end`: "the screen saver is still on: left alone", saver and its window still up
  (`end` 1.05 s through the relay); 0.1.6 stopped it here. Its window closed with `Action(back,13001)` (the saver is
  window 13001 there; 13000 is CoreELEC's settings): `screen_saver` true, `frogtv_saver_shown` false, then `end`:
  saver back about 4 s later (3 s of looking first, then under a second to start; `end` 4.78 s).

## What Mitchell should know (told when it was installed)

* Claude's first button press ends the screen saver, and Kodi's CEC settings then turn the TV on and switch it to
  FrogTV, like any remote button. The box cannot see what the TV shows, so it may take the TV from another input.
  Starting playback does the same. FrogTV cannot switch the TV off afterwards (the remote pack keeps CEC standby off),
  so the screen saver blacks the screen.
* Switch off: Add-ons > Program add-ons > Claude test link (or `sh /tmp/tl.sh off` over ssh).

## Install, pairing, updates

* Installer: `testlink/install.sh` on branch `claude/project-thread-uqahud` of `frogman377/frogtv-updates`. On the
  box: `curl -fsSL <raw url>/testlink/install.sh -o /tmp/tl.sh && sh /tmp/tl.sh` (also `off`, `status`,
  `uninstall`). It checks the zip's SHA-256, installs, enables, writes and starts the system service.
* A new box waits (log: "pairing closed") until Claude runs `pair --minutes 30`; it registers within a minute. Then
  `pair --minutes 0`, and write its id to `keys/box.txt`. `forget BOX_ID` removes one. Mitchell's box: `68f3cfa6d764b87b`
  (name FrogTV), installed 20 Dec 00:25 UTC, 0.1.2 from 01:32 UTC, 0.1.3 02:57 UTC, 0.1.4 03:35 UTC (after the
  reboot that cleared the 20 Dec driver crash), 0.1.5 (volume not mute, frozen-player restart, banner) 20 Dec ~05:15
  UTC, 0.1.6 (web server channel, after the 03:23 CST player crashes) 20 Dec 09:54 UTC, 0.1.7 (screen saver left on at
  the end) 20 Dec 15:45 UTC, 0.1.8 (built-ins queued, never waited for; mute refused) 23 Dec 02:42 UTC, 0.1.9 (the same plus the frozen-player
  report) 23 Dec. The banner needs skin.frogtv 0.3.2+ (window 1140); an older skin simply shows none.
* New agent version: bump `addon.xml`, `tools/build.py --key keys/testlink-signing-key.pem --extra-key
  keys/connector-public-key.pem` (the box must keep accepting the connector), then
  `frogtv-testlink.py selfupdate dist/service.frogtv.testlink-X.zip` (it restarts itself); also commit the zip and
  `install.sh` to the branch. The restart ends a test session, so the tool refuses the update while a session is on
  or another thread's `box-claim.json` is live (`--now` overrules; 23 Dec the 0.1.8 update cut into another thread's
  timing run). The restart also ends every program a `sh` job left running on the box (a background poller, for
  example). Never build Mitchell's zip with `keys/connector-dev-key.pem` (local tests only).
* Relay: redeploy through the Cloudflare connector (PUT the script with the DO binding `LINK` -> class `Link`, the
  `CLAUDE_TOKEN` secret, no migrations block after the first upload).
* **Never** bundle it in an image, put it on an update list or a gift box.

## Claude connector (MCP): the box in any Claude app

```
Claude app --MCP over HTTPS, OAuth--> connector Worker frogtv-box --signed job--> relay --> box (guard as above)
```

* **Address:** `https://frogtv-box.frogtv.workers.dev/mcp` (Worker `frogtv-box`, one Durable Object class `Gate` with
  SQLite, service binding `RELAY` to the relay Worker). Source `connector/src/index.js`, version 0.1.0.
* **Signing in:** a Claude app registers itself (dynamic client registration; only Claude's own callback addresses or
  a loopback address for Claude Code), the owner presses "Show a code on my TV", the box shows an 8-digit code for
  3 minutes (silent note, no chime), and the owner types it in. So only someone who can see the TV can connect an app.
  Limits: one code per 20 s, 12 codes a day, 5 tries per code, 10 wrong codes a day pause sign-in for a day.
  Access tokens last an hour, refresh tokens 90 days and change on every use (PKCE S256, single-use codes).
* **Tools (14):** `box_look`, `box_status`, `box_screenshot` (the player's own screenshot; `screen_memory: true`
  only when the player does not answer, connector 0.1.1+), `box_press`, `box_type_text`, `box_builtin`, `box_jsonrpc`, `box_logs`,
  `box_shell`, `box_upload_link` + `box_install_addon` / `box_save_file` (files up to 48 MB through the connector;
  the box fetches them itself), `box_install_addon` from a GitHub or addons.coreelec.org address with sha256,
  `box_end_session`, `box_job_result` (a job that takes longer than ~45 s keeps running; ask for it later).
  Every job is signed and goes through the box's guard; force and sound_ok are only for the owner's say-so.
  Connector 0.1.3: `box_builtin` says what it does (queued, never waited for; which commands wake the screen saver
  first; mute refused) and takes `wake` true/false.
* **Keys:** the connector signs with its own RSA-3072 key, made inside Cloudflare on 20 Dec (the private half never
  left it; Worker secret `SIGNING_KEY`). Its public half is `keys/connector-public-key.pem`, built into the add-on
  (0.1.3+). Other Worker secrets: `RELAY_TOKEN` (= the relay's `CLAUDE_TOKEN`), `ADMIN_TOKEN`
  (`keys/connector-admin-token.txt`), `BOX_ID` (Mitchell's box).
* **Admin** (`Authorization: Bearer <admin token>`): `GET /admin/state` (apps, sign-ins, counters),
  `POST /admin/revoke` `{"all": true}` or `{"client": "<id>"}` (+ `"forget_apps": true`), `POST /admin/unlock`
  (clears the wrong-code pause), `POST /admin/box` `{"box": "<id>"}` (empty clears; for tests on another box),
  `POST /admin/test-token` `{"minutes": 10}` (an access token for Claude's own checks, at most 30 minutes; revoke
  client `admin-test` afterwards).
* **Owner set-up (Mitchell):** claude.ai > Settings > Connectors > Add custom connector, address above, Connect,
  "Show a code on my TV", type the code. Claude Code: `claude mcp add --transport http frogtv-box --scope user
  https://frogtv-box.frogtv.workers.dev/mcp`, then `/mcp` > frogtv-box > Authenticate.
* **Deploy:** `python3 connector/build.py` makes `connector/dist/frogtv-box.js` (no comments; it refuses backticks and
  dollar-brace because the upload wraps the file in a template string). Upload through the Cloudflare connector:
  PUT `/accounts/<id>/workers/scripts/frogtv-box` (multipart: metadata `main_module`, `compatibility_date`
  2026-06-01, bindings `GATE` -> `Gate` and service `RELAY` -> `frogtv-testlink`, `keep_bindings: ["secret_text"]`
  so the secrets stay; the `migrations` block (v1, `new_sqlite_classes: ["Gate"]`) only went with the first upload).
* **Local test:** relay `npx wrangler dev --port 8787 --inspector-port 9231` in `relay/`, connector
  `npx wrangler dev --port 8788` in `connector/` with a `.dev.vars` (SIGNING_KEY = `keys/connector-dev-key.pem` on one
  line, RELAY_TOKEN, ADMIN_TOKEN, BOX_ID of the test player, `RELAY_URL=http://127.0.0.1:8787`), the cloud test
  player's add-on built with `--extra-key keys/connector-dev-key.pem`, then `python3 connector/test/e2e.py
  http://127.0.0.1:8788 start`, read the code off a screenshot, `finish CODE`, `tools`, `call NAME '{...}'`.

## Source and tests

Source: repo `frogman377/frogtv`, folder `devtools/testlink` (add-on, relay, connector, CLI, build scripts, tests).
120 unit tests: `python3 -m unittest discover -s tests` (also under python3.11, the box's version; `test_frozen.py` builds `stuck.c` with the machine's C compiler). Cloud checks done on a Kodi 20.5 test player through the
real relay: screenshots (1.3 MB, several parts), 3 MB files both ways, key presses, sound off and back, owner
takeover, quiet hours, forged and replayed jobs, installing an add-on and its update, self-update, a new box waiting
for pairing. 0.1.5 (20 Dec, Kodi 20.5 with the FrogTV skin): banner up 52-77 ms after a job (median 65), gone with the session (owner press ~3 s, `end` at once), buttons still reach the screen under it, idle processor use the same with it up; volume 72 -> 0 -> 72, raised volume back to 0 within one tick. Connector (local, 20 Dec): every sign-in and token rule, all 14 tools, a 2.5 MB upload, an install
from GitHub, a job that outlived its wait.
On Mitchell's box (20 Dec): look-only jobs, both screenshot kinds, logs, self-update (about 15 s), the guard
refusing while he used the remote, and two forced sessions (his go-ahead): muted + passthrough off during,
both back after, on-screen notes "Claude is testing / Sound is off. Any button ends it." and "Claude is done
testing / Sound is back.". ALSA's owner_pid on the box is the player's AESink thread (0.1.1 resolves it).
Box speed (0.1.3): a screenshot used 39 MB of memory at its peak in 0.1.2 and 13 MB in 0.1.3 (960 px: 21 MB to 8 MB),
in the same 0.14 s; on-screen notes no longer play the click sound.
Box speed (0.1.4, 20 Dec): player screenshot 1.29 s to 0.51-0.69 s on the box (no `sync`, done when the PNG's end
chunk is written); agent 17.9 MB resident, 18.1 MB peak after screenshots (0.1.2: 34 MB, 50 MB peak), 4 threads,
idle CPU about 0.2% of one core. Connector tools on the real box: 0.56-1.17 s each.
