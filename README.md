# multi-platform-broadcast

send photos from a mac, as you, over imessage, telegram, wechat and whatsapp, from the command line or from an iphone app. images only: no part of it can send text.

every photo goes out in a "travel log" frame: the photo as a rounded rectangle on black, with a title and the date and time above it and the place and weather below, read from the photo's own exif data. the frame is always 3:4, the tallest picture chat apps show whole (less the sliver messages hides), and the photo is the middle of the picture cropped to fill it, a little taller than square; that crop is what the phone's camera shows. the title is "Leo's Travel Log" unless the phone app's owner changes it by tapping it on the camera screen; it is one short line, 30 characters at most. the app also saves each photo it sends to the phone's library, as taken and framed, in one "Travel Log" album (if it is allowed full access to the library; with add-only access they are saved without the album).

```
multi-platform-broadcast <recipient> <image>...   send images
multi-platform-broadcast -n ...                   dry run
multi-platform-broadcast --rehearse ...           telegram/wechat/whatsapp: everything except the final send
multi-platform-broadcast --list                   saved recipients
multi-platform-broadcast --chats <name>           find imessage group chat ids by name
```

## parts

- `bin/multi-platform-broadcast`: the sender. recipients are names from `~/.config/multi-platform-broadcast/recipients` (see `recipients.example`).
- `frame/`: the travel log frame tool (swift). place names come from apple's geocoder, weather from open-meteo.
- `channels/`: telegram, wechat and whatsapp have no scripting interface, so these drive the apps' windows through accessibility. each one checks the open chat's name before pasting and refuses to send if there is any text in the box.
- `server/`: a small node receiver for the phone app. it listens only on the mac's tailscale address, pairs a phone with a six digit code, and only accepts requests signed by a paired phone's key. it keeps an uploaded photo for an hour so sharing it with several recipients uploads it once. the app lists the recipients by the app they go out over; an optional `~/.config/multi-platform-broadcast/app-names` file changes how a name is listed there: `fcc = FCC` gives it another name, and `me-whatsapp = testing` puts it in a "Testing" group at the bottom that isn't selected unless you tick it.
- `ios/`: the swiftui app. it opens on a camera that is already inside the travel log frame (with a button to choose photos instead), and sends the photo to everyone in the recipients list unless you uncheck some. the phone draws the frame itself (`TravelLog.swift`), on screen and as the picture that is sent, so what the camera shows is what goes out; the mac sends it as it is (`--framed`), adding only the strip of spare black that messages and whatsapp need under it. photos sent from the mac's command line are framed by `frame/travel-log.swift`, which draws the same frame separately, so a change to the look belongs in both.

## setup

mac only, and the paths assume the repo lives at `~/Developer/multi-platform-broadcast`.

1. `./build.sh` (needs the xcode command line tools)
2. link the commands: `ln -s "$PWD"/bin/* ~/.local/bin/`
3. copy `recipients.example` to `~/.config/multi-platform-broadcast/recipients` and edit it
4. the terminal needs permission to control Messages, accessibility access for the other apps, and full disk access for `--chats`
5. phone app: copy `ios/Config.swift.example` to `ios/multi-platform-broadcast/Config.swift` with your mac's tailscale name, build it in xcode with your own team, run `multi-platform-broadcast-remote serve` on the mac, then `multi-platform-broadcast-remote pair` and enter the code in the app

the window-driving senders need the mac unlocked and take over the keyboard and clipboard for a few seconds.
