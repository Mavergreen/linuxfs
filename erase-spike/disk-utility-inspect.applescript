on run
    set bundlePath to POSIX path of (path to me)
    set parentPath to do shell script "/usr/bin/dirname " & quoted form of bundlePath
    set resultPath to parentPath & "/ui-app-result.txt"
    try
        set attemptID to do shell script "/bin/cat " & quoted form of (parentPath & "/ui-run.txt")
        set testMode to do shell script "/bin/cat " & quoted form of (parentPath & "/ui-mode.txt")
        if testMode is "confirm-only" then
            set formatName to "Windows NTFS (linuxfs)"
        else if testMode is "apfs" then
            set formatName to "APFS (linuxfs)"
        else if testMode is "ext4" or testMode is "ext4-volume" then
            set formatName to "Linux ext4 (linuxfs)"
        else if testMode is "ntfs" or testMode is "ntfs-volume" then
            set formatName to "Windows NTFS (linuxfs)"
        else if testMode is "btrfs" or testMode is "btrfs-volume" then
            set formatName to "Linux btrfs (linuxfs)"
        else if testMode is "f2fs" or testMode is "f2fs-volume" then
            set formatName to "Linux F2FS (linuxfs)"
        else
            error "unknown confirmation mode"
        end if
        set modelName to "QEMU HARDDISK LFS" & attemptID & " Media"
        set expectedLabel to "268.4 MB " & modelName
        if testMode ends with "-volume" then
            set receipt to do shell script "/bin/cat " & quoted form of (parentPath & "/ui-scratch.txt")
            set diskToken to text 1 thru ((offset of " " in receipt) - 1) of receipt
            if diskToken does not start with "scratch=disk" then error "invalid scratch receipt"
            set expectedLabel to (text 9 thru -1 of diskToken) & "s1"
            if testMode is "ntfs-volume" then set expectedLabel to "PREVIOUS"
            set modelName to expectedLabel
            my requireLiveIdentity(parentPath, attemptID, expectedLabel)
        end if
        with timeout of 110 seconds
            tell application "System Events"
                tell process "Disk Utility"
                    if (count windows) is not 1 then error "expected one Disk Utility window"
                    set windowName to name of window 1
                    set directControls to get UI elements of window 1
                    set controlCount to count of directControls
                    set selectedText to my selectScratch(window 1, expectedLabel)
                    my revealErasePane(window 1)
                    my dismissUnreadableDiskAlert()
                    set frontmost to true
                    set formatReport to my inspectFormatOptions(window 1, formatName)
                    set controlReport to my describeChildren(window 1, 0)
                    my requestConfirmation(parentPath, attemptID, modelName, expectedLabel, formatName)
                    delay 1
                    if (count sheets of window 1) is not 1 then error "expected one confirmation sheet; no confirmation sent"
                    set confirmationReport to my describeChildren(sheet 1 of window 1, 0)
                    my checkConfirmation(parentPath, attemptID, modelName, expectedLabel, testMode is not "confirm-only")
                    if testMode is "confirm-only" then
                        set confirmationStatus to "not accepted"
                    else
                        my waitForEraseUI()
                        set confirmationStatus to "accepted"
                    end if
                end tell
            end tell
        end timeout
        if controlCount is 0 then error "window has no direct Accessibility children"
        set reportText to "OK: " & windowName & "; " & controlCount & " direct controls" & linefeed & "Selected: " & selectedText & linefeed & formatReport & controlReport & linefeed & "Confirmation (" & confirmationStatus & "):" & linefeed & confirmationReport
    on error errorText number errorNumber
        set reportText to "ERROR " & errorNumber & ": " & errorText
    end try
    do shell script "/usr/bin/printf '%s\\n' " & quoted form of reportText & " > " & quoted form of (resultPath & ".tmp") & " && /bin/mv " & quoted form of (resultPath & ".tmp") & " " & quoted form of resultPath
end run

-- For this probe, select the measured scratch row only. Do not invoke a button.
on selectScratch(diskWindow, diskLabel)
    tell application "System Events"
        set diskOutline to outline 1 of scroll area 1 of splitter group 1 of diskWindow
        set matchingIndexes to {}
        repeat with i from 1 to (count rows of diskOutline)
            if exists static text 1 of row i of diskOutline then
                if my exactText(value of static text 1 of row i of diskOutline, diskLabel) then set end of matchingIndexes to i as integer
            end if
        end repeat
        if (count matchingIndexes) is not 1 then error "scratch row is absent or ambiguous"
        set scratchIndex to item 1 of matchingIndexes
        set selected of row scratchIndex of diskOutline to true
        -- Selecting a disk changes the title, so resolve the window again.
        tell process "Disk Utility"
            if (count windows) is not 1 then error "expected one Disk Utility window after selection"
            set currentOutline to outline 1 of scroll area 1 of splitter group 1 of window 1
        end tell
        set selectedRows to (get rows of currentOutline whose selected is true)
        if (count selectedRows) is not 1 then error "expected only one selected row"
        set selectedLabel to value of static text 1 of item 1 of selectedRows as text
        if not my exactText(selectedLabel, diskLabel) then error "selected row is not the scratch row"
        return selectedLabel
    end tell
end selectScratch

-- Only the AXRadioButton in the tab group; never the AXButton in the pane.
on revealErasePane(diskWindow)
    tell application "System Events"
        set eraseTabs to (get radio buttons of tab group 1 of splitter group 1 of diskWindow whose name is "Erase")
        if (count eraseTabs) is not 1 then error "expected a single Erase tab radio button"
        set eraseTab to item 1 of eraseTabs
        if (role of eraseTab) is not "AXRadioButton" then error "refusing to press a non-tab control"
        perform action "AXPress" of eraseTab
        if (value of eraseTab) is not 1 then error "Erase tab did not become selected"
    end tell
end revealErasePane

-- The unformatted scratch disk may put a notification window over Disk Utility.
-- Dismiss only the measured three-button alert, using Ignore, never Initialize or Eject.
on dismissUnreadableDiskAlert()
    tell application "System Events"
        set ignoreButtons to {}
        repeat with ownerName in {"UserNotificationCenter", "DiskArbitrationAgent"}
            if exists process (ownerName as text) then
                repeat with alertWindow in (get windows of process (ownerName as text))
                    if my hasUnreadableText(alertWindow, 0) then
                        if (exists button "Initialize…" of alertWindow) and (exists button "Eject" of alertWindow) and (exists button "Ignore" of alertWindow) then set end of ignoreButtons to button "Ignore" of alertWindow
                    end if
                end repeat
            end if
        end repeat
        if (count ignoreButtons) > 1 then error "ambiguous unreadable-disk alerts"
        if (count ignoreButtons) is 1 then perform action "AXPress" of item 1 of ignoreButtons
    end tell
end dismissUnreadableDiskAlert

on hasUnreadableText(containerElement, depth)
    if depth > 4 then return false
    tell application "System Events"
        repeat with childElement in (get UI elements of containerElement)
            if (role of childElement is "AXStaticText") and ((value of childElement as text) is "The disk you inserted was not readable by this computer.") then return true
            if my hasUnreadableText(childElement, depth + 1) then return true
        end repeat
    end tell
    return false
end hasUnreadableText

on inspectFormatOptions(diskWindow, formatName)
    set reportText to ""
    tell application "System Events"
        set paneGroup to group 1 of tab group 1 of splitter group 1 of diskWindow
        set formatPopup to pop up button 1 of paneGroup
        set labelField to text field 1 of paneGroup
        if (name of labelField) is not "Name:" then error "unexpected Erase label field"
        perform action "AXPress" of formatPopup
        repeat 10 times
            if exists menu 1 of formatPopup then exit repeat
            delay 0.2
        end repeat
        set formatItems to (get menu items of menu 1 of formatPopup whose name is formatName)
        if (count formatItems) is not 1 then error "missing unique format choice: " & formatName
        click item 1 of formatItems
        if (value of formatPopup) is not formatName then error "format choice did not stick: " & formatName
        -- AXValue alone read back correctly in 49888501345, but the guest
        -- mounted both results as Untitled. Commit an actual field edit.
        if (frontmost of process "Disk Utility") is not true then error "Disk Utility lost frontmost status"
        try
            set value of attribute "AXFocused" of labelField to true
        end try
        repeat 12 times
            if (focused of labelField) is true then exit repeat
            if (frontmost of process "Disk Utility") is not true then error "Disk Utility lost frontmost status during Tab navigation"
            key code 48 -- Focus navigation only; never Return or Space.
            delay 0.15
        end repeat
        if (frontmost of process "Disk Utility") is not true or (focused of labelField) is not true then error "Erase label field did not take focus"
        keystroke "a" using command down
        keystroke "SPIKETEST"
        if not my exactText(value of labelField, "SPIKETEST") then error "typed Erase label did not stick"
        key code 48 -- Tab commits the edit without invoking a button.
        if (focused of labelField) is true or not my exactText(value of labelField, "SPIKETEST") then error "Erase label did not commit on focus loss"
        set reportText to "Verified choice: " & formatName & " / SPIKETEST" & linefeed
    end tell
    return reportText
end inspectFormatOptions

on requireLiveIdentity(parentPath, attemptID, expectedLabel)
    set guardPath to parentPath & "/../erase-spike/disk-utility-identity.py"
    set beforeIdentity to do shell script "/bin/cat " & quoted form of (parentPath & "/ui-scratch.txt")
    set extraArg to " blank"
    if expectedLabel starts with "disk" or expectedLabel is "PREVIOUS" then set extraArg to " volume"
    set liveIdentity to do shell script "/usr/bin/sudo -n /usr/bin/python -B -E " & quoted form of guardPath & " " & quoted form of attemptID & extraArg
    if expectedLabel starts with "disk" then
        set tokenName to text 9 thru ((offset of " " in liveIdentity) - 1) of liveIdentity
        if not my exactText(tokenName & "s1", expectedLabel) then error "wrong volume identifier"
    end if
    if not my exactText(liveIdentity, beforeIdentity) then error "scratch identity changed before a GUI action"
end requireLiveIdentity

on requireScratchSelection(modelName, expectedLabel, attemptID)
    tell application "System Events" to tell process "Disk Utility"
        if (count windows) is not 1 then error "unexpected Disk Utility window count"
        if not my exactText(name of window 1, modelName) then error "unexpected Disk Utility title " & (name of window 1)
        set diskOutline to outline 1 of scroll area 1 of splitter group 1 of window 1
        set selectedRows to (get rows of diskOutline whose selected is true)
        if (count selectedRows) is not 1 then error "expected only one selected row"
        if not my exactText(value of static text 1 of item 1 of selectedRows, expectedLabel) then error "wrong disk selected before a GUI action"
        if expectedLabel starts with "disk" or expectedLabel is "PREVIOUS" then
            set parentLabel to "268.4 MB QEMU HARDDISK LFS" & attemptID & " Media"
            set volumeCount to 0
            repeat with i from 1 to (count rows of diskOutline)
                if exists static text 1 of row i of diskOutline then
                    if my exactText(value of static text 1 of row i of diskOutline, expectedLabel) then
                        set volumeCount to volumeCount + 1
                        if i < 2 then error "missing scratch parent"
                        if not my exactText(value of static text 1 of row (i - 1) of diskOutline, parentLabel) then error "wrong scratch parent"
                    end if
                end if
            end repeat
            if volumeCount is not 1 then error "ambiguous scratch volume"
        end if
    end tell
end requireScratchSelection

on requestConfirmation(parentPath, attemptID, modelName, expectedLabel, formatName)
    my requireLiveIdentity(parentPath, attemptID, expectedLabel)
    my requireScratchSelection(modelName, expectedLabel, attemptID)
    tell application "System Events" to tell process "Disk Utility"
        if exists sheet 1 of window 1 then error "unexpected pre-existing Disk Utility sheet"
        set eraseGroup to tab group 1 of splitter group 1 of window 1
        if (value of radio button "Erase" of eraseGroup) is not 1 then error "Erase tab is not selected"
        set paneGroup to group 1 of eraseGroup
        if not my exactText(value of pop up button 1 of paneGroup, formatName) then error "wrong format before requesting confirmation"
        if not my exactText(value of text field 1 of paneGroup, "SPIKETEST") then error "wrong label before requesting confirmation"
        set eraseButtons to (get buttons of paneGroup whose name is "Erase…" and enabled is true)
        if (count eraseButtons) is not 1 then error "missing unique enabled Erase… button"
        perform action "AXPress" of item 1 of eraseButtons
    end tell
end requestConfirmation

on checkConfirmation(parentPath, attemptID, modelName, expectedLabel, performClick)
    my requireLiveIdentity(parentPath, attemptID, expectedLabel)
    my requireScratchSelection(modelName, expectedLabel, attemptID)
    set expectedPrompt to "Are you sure you want to erase the disk “" & modelName & "”?"
    if expectedLabel starts with "disk" or expectedLabel is "PREVIOUS" then set expectedPrompt to "Are you sure you want to erase the partition “" & expectedLabel & "”?"
    tell application "System Events" to tell process "Disk Utility"
        if (count sheets of window 1) is not 1 then error "unexpected confirmation sheet count"
        set eraseSheet to sheet 1 of window 1
        set promptMatches to 0
        repeat with textElement in (get static texts of eraseSheet)
            if my exactText(value of textElement, expectedPrompt) then set promptMatches to promptMatches + 1
        end repeat
        if promptMatches is not 1 then error "unexpected confirmation " & my describeChildren(eraseSheet, 0)
        set confirmButtons to {}
        repeat with sheetButton in (get buttons of eraseSheet)
            if (enabled of sheetButton is true) and my exactText(name of sheetButton, "Erase") then set end of confirmButtons to contents of sheetButton
        end repeat
        if (count confirmButtons) is not 1 then error "missing unique enabled confirmation button"
        set confirmButton to item 1 of confirmButtons
        if (enabled of confirmButton is not true) or not my exactText(name of confirmButton, "Erase") then error "confirmation button changed"
        if performClick then perform action "AXPress" of confirmButton
    end tell
end checkConfirmation

on exactText(actualText, expectedText)
    if actualText is missing value then return false
    try
        do shell script "/bin/test " & quoted form of (actualText as text) & " = " & quoted form of (expectedText as text)
        return true
    on error errorText number errorNumber
        if errorNumber is 1 then return false
        error errorText number errorNumber
    end try
end exactText

on waitForEraseUI()
    set idleCount to 0
    repeat 100 times
        delay 1
        tell application "System Events" to tell process "Disk Utility"
            if (count windows) is 1 and (count sheets of window 1) is 0 then
                set idleCount to idleCount + 1
            else
                set idleCount to 0
            end if
        end tell
        if idleCount is 3 then return
    end repeat
    error "Disk Utility did not return to a single window without sheets"
end waitForEraseUI

on describeChildren(parentElement, depth)
    set reportText to ""
    tell application "System Events"
        set controls to get UI elements of parentElement
        repeat with i from 1 to (count controls)
            set childElement to UI element i of parentElement
            set roleText to "?"
            set nameText to ""
            set valueText to ""
            try
                set roleText to role of childElement as text
            end try
            try
                set nameText to name of childElement as text
            end try
            try
                set valueText to value of childElement as text
            end try
            set reportText to reportText & depth & " | " & roleText & " | " & nameText & " | " & valueText & linefeed
            if depth < 5 then set reportText to reportText & my describeChildren(childElement, depth + 1)
        end repeat
    end tell
    return reportText
end describeChildren
