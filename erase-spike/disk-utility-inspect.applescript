on run
    set bundlePath to POSIX path of (path to me)
    set parentPath to do shell script "/usr/bin/dirname " & quoted form of bundlePath
    set resultPath to parentPath & "/ui-app-result.txt"
    try
        set expectedLabel to do shell script "/bin/cat " & quoted form of (parentPath & "/ui-expected-row.txt")
        with timeout of 15 seconds
            tell application "System Events"
                tell process "Disk Utility"
                    if (count windows) is not 1 then error "expected one Disk Utility window"
                    set windowName to name of window 1
                    set directControls to get UI elements of window 1
                    set controlCount to count of directControls
                    set selectedText to my selectScratch(window 1, expectedLabel)
                    my revealErasePane(window 1)
                    set controlReport to my describeChildren(window 1, 0)
                end tell
            end tell
        end timeout
        if controlCount is 0 then error "window has no direct Accessibility children"
        set reportText to "OK: " & windowName & "; " & controlCount & " direct controls" & linefeed & "Selected: " & selectedText & linefeed & controlReport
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
