on run
    set bundlePath to POSIX path of (path to me)
    set parentPath to do shell script "/usr/bin/dirname " & quoted form of bundlePath
    set resultPath to parentPath & "/ui-app-result.txt"
    try
        set attemptID to do shell script "/bin/cat " & quoted form of (parentPath & "/ui-run.txt")
        set modelName to "QEMU HARDDISK LFS" & attemptID & " Media"
        set expectedLabel to "268.4 MB " & modelName
        with timeout of 15 seconds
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
                    set formatReport to my inspectFormatOptions(window 1)
                    set controlReport to my describeChildren(window 1, 0)
                    my requestConfirmation(parentPath, attemptID, modelName, expectedLabel)
                    delay 1
                    if (count sheets of window 1) is not 1 then error "expected one confirmation sheet; no confirmation sent"
                    set confirmationReport to my describeChildren(sheet 1 of window 1, 0)
                end tell
            end tell
        end timeout
        if controlCount is 0 then error "window has no direct Accessibility children"
        set reportText to "OK: " & windowName & "; " & controlCount & " direct controls" & linefeed & "Selected: " & selectedText & linefeed & formatReport & controlReport & linefeed & "Confirmation (not accepted):" & linefeed & confirmationReport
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
                if (value of static text 1 of row i of diskOutline as text) is diskLabel then set end of matchingIndexes to i as integer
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
        if selectedLabel is not diskLabel then error "selected row is not the scratch row"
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

on inspectFormatOptions(diskWindow)
    set reportText to ""
    tell application "System Events"
        set paneGroup to group 1 of tab group 1 of splitter group 1 of diskWindow
        set formatPopup to pop up button 1 of paneGroup
        set labelField to text field 1 of paneGroup
        if (name of labelField) is not "Name:" then error "unexpected Erase label field"
        repeat with filesystem in {"Linux ext4 (linuxfs)", "Windows NTFS (linuxfs)"}
            set formatName to filesystem as text
            perform action "AXPress" of formatPopup
            repeat 10 times
                if exists menu 1 of formatPopup then exit repeat
                delay 0.2
            end repeat
            set formatItems to (get menu items of menu 1 of formatPopup whose name is formatName)
            if (count formatItems) is not 1 then error "missing unique format choice: " & formatName
            click item 1 of formatItems
            if (value of formatPopup) is not formatName then error "format choice did not stick: " & formatName
            set value of labelField to "SPIKETEST"
            if (value of labelField) is not "SPIKETEST" then error "Erase label did not stick"
            set reportText to reportText & "Verified choice: " & formatName & " / SPIKETEST" & linefeed
        end repeat
    end tell
    return reportText
end inspectFormatOptions

-- Stop at the first sheet. This probe contains no action on the sheet itself.
on requestConfirmation(parentPath, attemptID, modelName, expectedLabel)
    set guardPath to parentPath & "/../erase-spike/disk-utility-identity.py"
    set beforeIdentity to do shell script "/bin/cat " & quoted form of (parentPath & "/ui-scratch.txt")
    set liveIdentity to do shell script "/usr/bin/sudo -n /usr/bin/python -B -E " & quoted form of guardPath & " " & quoted form of attemptID
    if liveIdentity is not beforeIdentity then error "scratch identity changed before requesting confirmation"
    tell application "System Events" to tell process "Disk Utility"
        if (count windows) is not 1 then error "unexpected Disk Utility window count"
        if (name of window 1) is not modelName then error "unexpected Disk Utility title before requesting confirmation"
        if exists sheet 1 of window 1 then error "unexpected pre-existing Disk Utility sheet"
        set diskOutline to outline 1 of scroll area 1 of splitter group 1 of window 1
        set selectedRows to (get rows of diskOutline whose selected is true)
        if (count selectedRows) is not 1 then error "expected only one selected row"
        if (value of static text 1 of item 1 of selectedRows as text) is not expectedLabel then error "wrong disk selected before requesting confirmation"
        set eraseGroup to tab group 1 of splitter group 1 of window 1
        if (value of radio button "Erase" of eraseGroup) is not 1 then error "Erase tab is not selected"
        set paneGroup to group 1 of eraseGroup
        if (value of pop up button 1 of paneGroup) is not "Windows NTFS (linuxfs)" then error "wrong format before requesting confirmation"
        if (value of text field 1 of paneGroup) is not "SPIKETEST" then error "wrong label before requesting confirmation"
        set eraseButtons to (get buttons of paneGroup whose name is "Erase…" and enabled is true)
        if (count eraseButtons) is not 1 then error "missing unique enabled Erase… button"
        perform action "AXPress" of item 1 of eraseButtons
    end tell
end requestConfirmation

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
