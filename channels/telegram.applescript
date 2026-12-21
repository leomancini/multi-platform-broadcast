-- sends ONE IMAGE FILE to a telegram chat by driving Telegram.app. images only:
-- there is no text mode, and the photo preview's caption is left empty.
-- usage: osascript telegram.applescript <send|dry> <phone> <expected chat title> <image path>
-- the chat is opened by phone number, and nothing is pasted unless the open
-- chat's header matches the expected title exactly. "dry" does everything
-- except the final send, then clears what it pasted.

on run {mode, phone, expectedTitle, payload}
  set savedClipboard to ""
  try
    set savedClipboard to (the clipboard as text)
  end try

  do shell script "open " & quoted form of ("tg://resolve?phone=" & phone)
  tell application "Telegram" to activate

  -- wait for the right chat to be open
  set title to ""
  repeat 20 times
    delay 0.5
    set title to my chatTitle()
    if title is expectedTitle then exit repeat
  end repeat
  if title is not expectedTitle then error "telegram: expected chat \"" & expectedTitle & "\" but found \"" & title & "\". nothing sent."

  tell application "System Events" to tell process "Telegram"
    set frontmost to true
    delay 0.3
    if not frontmost then error "telegram: couldn't bring the window to the front (is the screen locked?). nothing sent."
  end tell

  -- no leftover draft may ride along as a caption: the message box must be empty
  if my textAreaValue("Write a message...") is not "" then error "telegram: there's an unsent draft in this chat. clear it first. nothing sent."

  set the clipboard to (POSIX file payload)
  delay 0.3
  if my chatTitle() is not expectedTitle then error "telegram: chat changed before pasting. nothing sent."
  tell application "Telegram" to activate
delay 0.4
tell application "System Events"
  -- keystrokes go to whichever app is in front, so check it really is telegram
  if (name of first process whose frontmost is true) is not "Telegram" then error "telegram: another app is in front. nothing sent."
  keystroke "v" using command down
end tell

  -- the media preview must appear, with exactly one item
  set ready to false
  repeat 16 times
    delay 0.5
    if my hasElement("AXStaticText", "1 Media", true) and my hasElement("AXButton", "Send", false) then
      set ready to true
      exit repeat
    end if
  end repeat
  if not ready then
    my pressButton("Close")
    error "telegram: the photo preview didn't appear. nothing sent."
  end if

  if my textAreaValue("Add a caption...") is not "" then
    my pressButton("Close")
    error "telegram: the photo preview has caption text in it. nothing sent."
  end if

  if mode is "send" then
    my pressButton("Send")
    repeat 20 times
      delay 0.5
      if not my hasElement("AXButton", "Send", false) then exit repeat
    end repeat
    if my hasElement("AXButton", "Send", false) then error "telegram: pressed send but the preview is still open. check the app."
  else
    my pressButton("Close")
  end if

  try
    set the clipboard to savedClipboard
  end try
  return "ok"
end run

-- the open chat's name: the first button after the sidebar's tab bar
on chatTitle()
  tell application "System Events" to tell process "Telegram"
    try
      set els to entire contents of window 1
      set pastTabs to false
      repeat with e in els
        try
          set r to role of e
          if r is "AXTabGroup" then
            set pastTabs to true
          else if pastTabs and r is "AXButton" then
            return (description of e) as text
          end if
        end try
      end repeat
    end try
  end tell
  return ""
end chatTitle

on hasElement(wantedRole, wanted, matchValue)
  tell application "System Events" to tell process "Telegram"
    try
      set els to entire contents of window 1
      repeat with e in els
        try
          if role of e is wantedRole then
            if matchValue then
              if (value of e as text) is wanted then return true
            else
              if (description of e as text) is wanted then return true
            end if
          end if
        end try
      end repeat
    end try
  end tell
  return false
end hasElement

on pressButton(wanted)
  tell application "System Events" to tell process "Telegram"
    set els to entire contents of window 1
    repeat with e in els
      try
        if role of e is "AXButton" and (description of e as text) is wanted then
          perform action "AXPress" of e
          return true
        end if
      end try
    end repeat
  end tell
  return false
end pressButton

-- the contents of a text box, found by its placeholder; "?" if it isn't there
on textAreaValue(placeholder)
  tell application "System Events" to tell process "Telegram"
    set els to entire contents of window 1
    repeat with e in els
      try
        if role of e is "AXTextArea" and (description of e as text) is placeholder then return (value of e as text)
      end try
    end repeat
  end tell
  return "?"
end textAreaValue
