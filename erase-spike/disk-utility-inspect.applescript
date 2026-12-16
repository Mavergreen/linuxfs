on run
    set bundlePath to POSIX path of (path to me)
    set parentPath to do shell script "/usr/bin/dirname " & quoted form of bundlePath
    set resultPath to parentPath & "/ui-app-result.txt"
    try
        with timeout of 15 seconds
            tell application "System Events"
                tell process "Disk Utility"
                    if (count windows) is not 1 then error "expected one Disk Utility window"
                    set windowName to name of window 1
                    set directControls to get UI elements of window 1
                    set controlCount to count of directControls
                    set controlReport to my describeChildren(window 1, 0)
                end tell
            end tell
        end timeout
        if controlCount is 0 then error "window has no direct Accessibility children"
        set reportText to "OK: " & windowName & "; " & controlCount & " direct controls" & linefeed & controlReport
    on error errorText number errorNumber
        set reportText to "ERROR " & errorNumber & ": " & errorText
    end try
    do shell script "/usr/bin/printf '%s\\n' " & quoted form of reportText & " > " & quoted form of (resultPath & ".tmp") & " && /bin/mv " & quoted form of (resultPath & ".tmp") & " " & quoted form of resultPath
end run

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
