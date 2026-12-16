# Require one refusal and exactly one log message for each declared argument.
{
    p = index($0, "fs=" fs " ")
    if (!p) next
    message = substr($0, p + length(fs) + 4)
    if (match(message, /^argv\[[1-9][0-9]*\]=<.*>$/)) {
        match(message, /^argv\[[0-9]+/)
        n = substr(message, 6, RLENGTH - 5) + 0
        seen[n]++
        count++
    } else if (match(message, /^refusing to format \([1-9][0-9]* arguments\)$/)) {
        match(message, /[0-9]+/)
        total = substr(message, RSTART, RLENGTH) + 0
        refusals++
    }
}
END {
    if (refusals != 1 || total != count) exit 1
    for (i = 1; i <= total; i++) if (seen[i] != 1) exit 1
}
