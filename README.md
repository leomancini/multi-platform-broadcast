# multi-platform-broadcast

send photos from an iphone app, as you, through a mac, over imessage, telegram, wechat and whatsapp. images only: no part of it can send text.

every photo goes out in a "travel log" frame: the photo as a rounded rectangle on black, with a title and the date and time above it and the place and weather below. the frame is always 3:4, the tallest picture chat apps show whole (less the sliver messages hides), and the photo is the middle of the picture cropped to fill it, a little taller than square; that crop is what the phone's camera shows. the title is "Leo's Travel Log" unless the phone app's owner changes it by tapping it on the camera screen; it is one short line, 30 characters at most. the app saves every photo to the phone's library: one just taken both as taken and framed, one chosen from the library framed. the framed copy of a photo that was sent also goes into one "Travel Log" album (if the app is allowed full access to the library; with add-only access there is no album).

the phone app is the only way to send. the mac receives the framed photo and delivers it; its script is not for sending photos of your own, and refuses any that don't come marked as framed. what is left to run by hand is for setting up and testing:

```
multi-platform-broadcast --list                    saved recipients
multi-platform-broadcast --chats <name>            find imessage group chat ids by name
multi-platform-broadcast --framed --rehearse ...   telegram/wechat/whatsapp: everything except the final send
```

## parts

- `bin/multi-platform-broadcast`: the sender the receiver calls for each recipient. recipients are names from `~/.config/multi-platform-broadcast/recipients` (see `recipients.example`).
- `frame/`: `pad`, which adds the strip of spare black some chat apps need under a framed photo (swift).
- `channels/`: telegram, wechat and whatsapp have no scripting interface, so these drive the apps' windows through accessibility. each one checks the open chat's name before pasting and refuses to send if there is any text in the box.
- `server/`: a small node receiver for the phone app. it listens only on the mac's tailscale address, pairs a phone with a six digit code, and only accepts requests signed by a paired phone's key. it keeps an uploaded photo for an hour so sharing it with several recipients uploads it once. the app lists the recipients by the app they go out over; an optional `~/.config/multi-platform-broadcast/app-names` file changes how a name is listed there: `fcc = FCC` gives it another name, and `me-whatsapp = testing` puts it in a "Testing" group at the bottom that isn't selected unless you tick it.
- `ios/`: the swiftui app. it opens on a camera that is already inside the travel log frame (with a button to choose photos instead), and sends the photo to everyone in the recipients list unless you uncheck some. the phone draws the frame itself (`TravelLog.swift`), on screen and as the picture that is sent, so what the camera shows is what goes out; the mac sends it as it is, adding only the strip of spare black that messages, whatsapp and telegram need under it. place names come from apple's geocoder, weather from open-meteo. the three dots on the camera screen choose the camera and the frame's options: its label, whether the place names its state or country, a grid to frame by, and whether photos from the library are captioned with their own date, place and weather or the current ones.

## setup

mac only, and the paths assume the repo lives at `~/Developer/multi-platform-broadcast`.

1. `./build.sh` (needs the xcode command line tools)
2. link the commands: `ln -s "$PWD"/bin/* ~/.local/bin/`
3. copy `recipients.example` to `~/.config/multi-platform-broadcast/recipients` and edit it
4. the terminal needs permission to control Messages, accessibility access for the other apps, and full disk access for `--chats`
5. phone app: copy `ios/Config.swift.example` to `ios/multi-platform-broadcast/Config.swift` with your mac's tailscale name, build it in xcode with your own team, run `multi-platform-broadcast-remote serve` on the mac, then `multi-platform-broadcast-remote pair` and enter the code in the app

to put a new build on the phone from anywhere: `ios/send-to-phone`, on any mac. it sends the app's code to the mac named in `OTA_HOST` (`home-desk-mac` unless set), which builds it and installs it over tailscale with [roamrunctl](https://github.com/mh-mobile/RoamRun). the phone has to be on wi-fi with tailscale on, and that mac logged in. it is paired once: `roamrunctl pair control --with <a mac on the phone's wi-fi> --as phone` on the building mac, `roamrunctl pair introduce --host <the building mac> --to <the phone>` on the other, then the code on the phone under settings, privacy & security, developer mode. whoever can use that pairing's key can see and operate the phone; removing the mac under developer mode takes it back.

each build also goes on an install page, for when the phone is only on cellular: open the address it prints in safari and tap install. `ios/send-to-phone --setup` starts the page's server once; serve and https certificates must be enabled for the tailnet. the page is [ios-ota-tailscale](https://github.com/vasilinoff/ios-ota-tailscale), copied in `ios/ota/`.

the window-driving senders need the mac unlocked and take over the keyboard and clipboard for a few seconds.
