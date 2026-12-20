# Claude test link (owner's box only)

Not part of the update channel: no list offers it and the publish tool never touches this folder. Never put it on a
gift box and never bundle it in an image.

`service.frogtv.testlink` lets Claude test FrogTV apps on the owner's own box from a cloud session: look at the
screen, press buttons, read logs and install test versions. The box only runs jobs signed with Claude's test link
key and reaches Claude through the owner's own relay (a Cloudflare Worker); nothing at home is opened to the internet.
Since 0.1.3 it also accepts jobs signed by the owner's Claude connector (Worker `frogtv-box`, its key made inside
Cloudflare), so the owner's own Claude apps can use the box with the same rules after signing in with a code shown
on the TV.
Since 0.1.4 its screenshots are always the player's own: it never reads the screen memory while anything plays (on
this box's kernel that read crashed the screen driver as a video started, 20 Dec).
Since 0.1.5 a small banner at the top right of the TV says when Claude is testing and what it is doing (FrogTV skin
0.3.3 or newer), the sound goes off by turning the player's own volume to 0 (never the player's mute, which a box on
a receiver sends to the receiver over HDMI), and a player that freezes during a test is restarted after 90 seconds
so the owner gets the box back with the sound on.

While Claude tests, the sound is off (volume 0 and passthrough off), the session ends the moment someone picks up the
remote, and nothing drives the screen during quiet hours (11 PM to 8 AM box time) or while something is playing.

Install or update (on the box, as root):

    curl -fsSL https://raw.githubusercontent.com/frogman377/frogtv-updates/claude/project-thread-uqahud/testlink/install.sh -o /tmp/tl.sh && sh /tmp/tl.sh

Switch off: Add-ons > Program add-ons > Claude test link, or `sh /tmp/tl.sh off`. Remove: `sh /tmp/tl.sh uninstall`.

`install.sh` checks the zip's SHA-256 before it installs anything.
