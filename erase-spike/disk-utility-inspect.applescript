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
                    set controlCount to count (entire contents of window 1)
                end tell
            end tell
        end timeout
        set reportText to "OK: " & windowName & "; " & controlCount & " accessible controls"
    on error errorText number errorNumber
        set reportText to "ERROR " & errorNumber & ": " & errorText
    end try
    do shell script "/usr/bin/printf '%s\\n' " & quoted form of reportText & " > " & quoted form of (resultPath & ".tmp") & " && /bin/mv " & quoted form of (resultPath & ".tmp") & " " & quoted form of resultPath
end run
