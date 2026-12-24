-- sends ONE IMAGE FILE to a wechat chat by driving WeChat.app.
-- usage: osascript wechat.applescript <send|dry> <chat name> <image path> <click tool> <scroll tool>
--
-- HARD RULE: wechat is photos only. this script has no text input of any kind:
-- the only thing it ever pastes is the image file, and it refuses to continue
-- unless the chat's message box is empty beforehand (send button disabled), so
-- no leftover draft text can go out with the photo. do not add a text mode.

on run {mode, chatName, imagePath, clickTool, scrollTool}
  if chatName is "WeChat" then error "wechat: unsupported chat name. nothing sent."
  tell application "WeChat" to activate
  delay 0.5

  if not my hasWindow(chatName) then my openChat(chatName, clickTool, scrollTool)
  if not my hasWindow(chatName) then error "wechat: couldn't open a chat named \"" & chatName & "\". nothing sent."

  -- bring that chat's own window to the front and confirm it really is that chat
  my raise(chatName)
  if my frontWindowName() is not chatName then my raise(chatName)
  if my frontWindowName() is not chatName then error "wechat: the \"" & chatName & "\" window didn't come to the front. nothing sent."
  if not my headerMatches(my headerText(chatName), chatName) then error "wechat: the window's header doesn't say \"" & chatName & "\". nothing sent."

  -- the message box must be empty before anything is pasted
  set s to my sendButton(chatName)
  if s is missing value then error "wechat: can't find the send button. nothing sent."
  if item 1 of s then error "wechat: there's already something in this chat's message box. clear it first. nothing sent."

  -- focus the message box (just above the toolbar row that holds the send button)
  set wb to my windowBounds(chatName)
  set cx to (item 1 of wb) + (item 3 of wb) / 2
  set cy to (item 3 of s) - 70
  do shell script quoted form of clickTool & " " & (cx as integer) & " " & (cy as integer)
  delay 0.4
  set s to my sendButton(chatName)
  if item 1 of s then error "wechat: the message box isn't empty. nothing sent."

  -- paste the image file, and only the image file
  set the clipboard to (POSIX file imagePath)
  delay 0.3
  set info to (clipboard info) as text
  if info does not contain "furl" then error "wechat: the clipboard doesn't hold the image file. nothing sent."
  if my frontWindowName() is not chatName then error "wechat: the chat window lost focus before pasting. nothing sent."
  tell application "System Events" to keystroke "v" using command down

  set pasted to false
  repeat 12 times
    delay 0.5
    set s to my sendButton(chatName)
    if s is not missing value and item 1 of s then
      set pasted to true
      exit repeat
    end if
  end repeat
  if not pasted then error "wechat: the photo didn't land in the message box. nothing sent."

  if my frontWindowName() is not chatName then
    error "wechat: the chat window lost focus after pasting. the photo is still in its message box, unsent."
  end if

  if mode is "send" then
    tell application "System Events" to key code 36
    repeat 20 times
      delay 0.5
      set s to my sendButton(chatName)
      if s is not missing value and not (item 1 of s) then return "ok"
    end repeat
    error "wechat: pressed return but the message box still has content. check the app."
  else
    tell application "System Events"
      keystroke "a" using command down
      delay 0.2
      key code 51
    end tell
    delay 0.5
    set s to my sendButton(chatName)
    if item 1 of s then error "wechat: rehearsal couldn't clear the message box. check the app."
    return "ok (rehearsal, not sent)"
  end if
end run

on hasWindow(nm)
  tell application "System Events" to tell process "WeChat"
    return (exists (first window whose name is nm))
  end tell
end hasWindow

on raise(nm)
  tell application "WeChat" to activate
  tell application "System Events" to tell process "WeChat"
    set frontmost to true
    perform action "AXRaise" of (first window whose name is nm)
  end tell
  delay 0.6
end raise

on frontWindowName()
  tell application "System Events"
    if (name of first process whose frontmost is true) is not "WeChat" then return ""
    tell process "WeChat"
      try
        return (name of (first window whose value of attribute "AXMain" is true)) as text
      end try
    end tell
  end tell
  return ""
end frontWindowName

on windowBounds(nm)
  tell application "System Events" to tell process "WeChat"
    set w to (first window whose name is nm)
    set {x, y} to position of w
    set {ww, hh} to size of w
    return {x, y, ww, hh}
  end tell
end windowBounds

-- the chat name shown at the top of the window (its first text element)
on headerText(nm)
  tell application "System Events" to tell process "WeChat"
    set w to (first window whose name is nm)
    set els to entire contents of w
    repeat with e in els
      try
        if (role of e as text) is "AXStaticText" then return (value of e as text)
      end try
    end repeat
  end tell
  return ""
end headerText

-- the header is the chat name, or for groups the name followed by the member
-- count in brackets, with or without a space before it: "name (4)" or "name(4)"
on headerMatches(header, nm)
  if header is nm then return true
  if header does not end with ")" then return false
  if header starts with (nm & " (") then
    set skip to 3
  else if header starts with (nm & "(") then
    set skip to 2
  else
    return false
  end if
  if (length of header) < (length of nm) + skip + 1 then return false
  set inner to text ((length of nm) + skip) thru -2 of header
  if inner is "" then return false
  repeat with c in (characters of inner)
    if (c as text) is not in "0123456789" then return false
  end repeat
  return true
end headerMatches

-- {enabled, x, y} of the send button, or missing value
on sendButton(nm)
  tell application "System Events" to tell process "WeChat"
    set w to (first window whose name is nm)
    set els to entire contents of w
    repeat with e in els
      try
        if (role of e as text) is "AXButton" and (title of e as text) is "Send" then
          set {x, y} to position of e
          return {enabled of e, x, y}
        end if
      end try
    end repeat
  end tell
  return missing value
end sendButton

-- finds the chat in the main window's list by its exact name and double-clicks
-- it, which opens it in its own window. it only looks at the top of the list
-- (the first ten or so chats, the ones in view once the list is scrolled all the
-- way up): the chats photos go to are recent ones, so that is where they are
on openChat(nm, clickTool, scrollTool)
  if not my hasWindow("WeChat") then error "wechat: the main window isn't open (is wechat logged in?). nothing sent."
  my raise("WeChat")
  set wb to my windowBounds("WeChat")
  set lx to (item 1 of wb) + 200
  set ly to (item 2 of wb) + 350
  do shell script quoted form of scrollTool & " " & lx & " " & ly & " 10 80"
  delay 1.5
  set hit to my findRow(nm)
  if hit is missing value then error "wechat: no chat named \"" & nm & "\" among the first chats in the list. nothing sent."
  do shell script quoted form of clickTool & " " & (item 1 of hit) & " " & (item 2 of hit) & " 2"
  repeat 10 times
    delay 0.5
    if my hasWindow(nm) then return
  end repeat
end openChat

-- the middle of the row with exactly that name, among the rows in view.
-- the rows are read straight from the list. asking the window for its "entire
-- contents" instead makes wechat scroll the list down a row or two each time it
-- is asked, so the top chat was never seen and the list crept down on every look
on findRow(nm)
  tell application "System Events" to tell process "WeChat"
    set L to my chatList(first window whose name is "WeChat", 0)
    if L is missing value then error "wechat: can't find the chat list. nothing sent."
    set {lx, ly} to position of L
    set {lw, lh} to size of L
    repeat with e in (UI elements of L)
      try
        set t to title of e as text
        if t is not "" and (paragraph 1 of t) is nm then
          set {x, y} to position of e
          set {ww, hh} to size of e
          set cy to y + hh / 2
          if ww > 0 and cy > ly + 5 and cy < ly + lh - 5 then return {(x + ww / 2) as integer, cy as integer}
        end if
      end try
    end repeat
  end tell
  return missing value
end findRow

-- the list named "Chats", looked for a few levels down through the window's groups
on chatList(e, depth)
  tell application "System Events"
    repeat with k in (UI elements of e)
      try
        set r to role of k as text
        if r is "AXList" and (title of k as text) is "Chats" then return contents of k
        if depth < 5 and (r is "AXGroup" or r is "AXSplitGroup") then
          set found to my chatList(k, depth + 1)
          if found is not missing value then return found
        end if
      end try
    end repeat
  end tell
  return missing value
end chatList
