# ABOUTME: Reads a secret at a hidden prompt into an exported global variable: setsecret NAME
# ABOUTME: The value never appears on the command line, so no history records it.
function setsecret --argument-names name --description "Read a secret at a hidden prompt and export it: setsecret NAME"
    if test -z "$name"
        echo "usage: setsecret NAME" >&2
        return 2
    end
    read -s -g -x -P "$name: " $name
end
