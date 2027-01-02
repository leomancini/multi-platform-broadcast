#!/bin/zsh
# builds the compiled helpers (needs the xcode command line tools)
cd "${0:A:h}" || exit 1
swiftc -O frame/pad.swift -o frame/pad &&
swiftc -O channels/src/click.swift -o channels/wechat-click &&
swiftc -O channels/src/scroll.swift -o channels/wechat-scroll &&
swiftc -O channels/src/whatsapp-ax.swift -o channels/whatsapp-ax &&
echo built
