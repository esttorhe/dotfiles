# ABOUTME: Keeps commands that start with a space, or carry a literal secret, out of fish history.
# ABOUTME: Atuin applies the same secret patterns through history_filter in its config.toml.
function fish_should_add_to_history
    # Defining this function turns off fish's own leading-space rule, so it is restated here.
    string match -qr '^\s' -- "$argv"; and return 1
    for pattern in \
        '(?i)^\s*set\s+(-\S+\s+)*\S*(key|token|secret|passw(or)?d|pw|credential)\S*\s+[^$(\s]' \
        '(?i)\b\w*(key|token|secret|passw(or)?d|pw|credential)\w*=[^$(\s]' \
        'ph[xc]_[A-Za-z0-9]{20,}'
        string match -qr -- $pattern "$argv"; and return 1
    end
    return 0
end
