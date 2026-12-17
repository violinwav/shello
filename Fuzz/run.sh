#!/usr/bin/env bash
# Builds Shello's fuzz targets with the swift.org toolchain on Linux, in Docker, and runs each one
# for a while: Fuzz/README.md. Xcode's toolchain rejects -sanitize=fuzzer (docs/spec/STACK.md
# section 11).
#
# Usage: Fuzz/run.sh [seconds]
#
# Each target runs for the given seconds, 60 by default, as the smoke run of STACK section 11. The
# repository is mounted read-only; the build, the corpus and any crash stay in the container, and a
# crash's input is printed in hex before the script fails.
set -euo pipefail

DIR=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$DIR/.." && pwd)
SECONDS_PER_TARGET=${1:-60}
# Swift 6.3.3 on Ubuntu 24.04, the Swift of Xcode 26.6, pinned by the digest of its multi-platform
# image. To move on, take the digest `docker buildx imagetools inspect swift:6.3` prints.
IMAGE=swift:6.3@sha256:c2f3ac2eb806ce43f68859c3d52bd3bb1cfc88672fb3a948b76e136d98e39278

[[ $SECONDS_PER_TARGET =~ ^[0-9]+$ ]] || {
    printf 'usage: %s [seconds]\n' "$0" >&2
    exit 64
}
command -v docker >/dev/null || {
    printf 'error: docker not found: install Docker Desktop\n' >&2
    exit 1
}

docker run --rm --volume "$REPO:/shello:ro" --workdir /tmp --env "SECONDS_PER_TARGET=$SECONDS_PER_TARGET" \
    "$IMAGE" bash -euo pipefail -c '
    swiftc --version | head -1

    # Runs the target $1 on its corpus, $1-corpus, for SECONDS_PER_TARGET seconds, and fails after
    # printing each input that made it trap.
    fuzz() {
        mkdir -p "$1-crashes"
        if ! "./$1" -max_total_time="$SECONDS_PER_TARGET" -print_final_stats=1 -artifact_prefix="$1-crashes/" \
            "$1-corpus"; then
            for crash in "$1-crashes"/*; do
                printf "Crashing input %s:\n" "$crash"
                od -A x -t x1z "$crash"
            done
            exit 1
        fi
    }

    # The SSH agent protocol (STACK section 7.3): the parser and the framing, as they ship, with the
    # target in one module.
    swiftc -sanitize=fuzzer,address -parse-as-library -O -g \
        /shello/Packages/ShelloKit/Sources/ShelloSecurity/SSHAgent/SSHAgentProtocol.swift \
        /shello/Fuzz/SSHAgentProtocol/FuzzTarget.swift \
        -o ssh-agent-protocol

    # Seeds: a request for identities and a sign request, framed, and the same unframed.
    mkdir -p ssh-agent-protocol-corpus
    printf "\x00\x00\x00\x01\x0b" >ssh-agent-protocol-corpus/identities
    printf "\x00\x00\x00\x14\x0d\x00\x00\x00\x03key\x00\x00\x00\x04data\x00\x00\x00\x00" \
        >ssh-agent-protocol-corpus/sign
    printf "\x0b" >ssh-agent-protocol-corpus/identities-unframed
    printf "\x0d\x00\x00\x00\x03key\x00\x00\x00\x04data\x00\x00\x00\x02" >ssh-agent-protocol-corpus/sign-unframed
    fuzz ssh-agent-protocol

    # tmux output (STACK section 7.6): the parsers of what tmux -V prints, of the sessions that
    # list-sessions lists in the format Shello gives it, of the sessions, windows and clients the tmux
    # browser lists, and of the names tmux lists escaped, as they ship, with the target in one module.
    swiftc -sanitize=fuzzer,address -parse-as-library -O -g \
        /shello/Packages/ShelloKit/Sources/ShelloTmux/TmuxVersion.swift \
        /shello/Packages/ShelloKit/Sources/ShelloTmux/TmuxSession.swift \
        /shello/Packages/ShelloKit/Sources/ShelloTmux/TmuxSnapshot.swift \
        /shello/Packages/ShelloKit/Sources/ShelloTmux/TmuxName.swift \
        /shello/Fuzz/TmuxOutput/FuzzTarget.swift \
        -o tmux-output

    # Seeds: versions as tmux 3.4, 3.7c and a development build print them, one after a message of
    # the day; sessions as tmux 3.4 lists them; what the tmux browser lists, as tmux 3.4 lists it, with
    # a name whose backslash it escaped and one with a quote, a semicolon and $(); the panes
    # of the pane map, as tmux 3.4 lists a window split three ways and a zoomed one; a session that
    # new-session started; the pane that new-window printed for a tmux action; a name that ends in a
    # semicolon; and a name with escapes, a $ that tmux 3.4 escaped and a #(). Octal escapes stand
    # for the backslashes, quotes and apostrophes.
    mkdir -p tmux-output-corpus
    printf "tmux 3.4\n" >tmux-output-corpus/version
    printf "tmux 3.7c\n" >tmux-output-corpus/version-with-letter
    printf "tmux next-3.6\n" >tmux-output-corpus/version-of-development-build
    printf "Shello test server\r\ntmux 3.2a\r\n" >tmux-output-corpus/version-after-motd
    printf "\$0\t1792738688\t0\t3\tmain\n\$1\t1792738688\t1\t1\tz\303\274rich-1\n\$4\t1792738688\t0\t1\tdot_x\n" \
        >tmux-output-corpus/sessions
    printf "S\t\$2\t1797461757\t1797461757\t0\ta\134\134b c\nS\t\$1\t1797461757\t1797461757\t0\tq\042; \$(id) z\303\274rich\n" \
        >tmux-output-corpus/snapshot
    printf "S\t\$0\t1797461757\t1797461758\t1\tmain\nW\t\$2\t@4\t0\t1\t0\t0\tsh\nW\t\$1\t@3\t0\t1\t0\t0\tw;\$(id)\n" \
        >>tmux-output-corpus/snapshot
    printf "W\t\$0\t@0\t0\t1\t0\t0\tzsh\nW\t\$0\t@1\t1\t0\t0\t1\tnvim edit\nW\t\$0\t@2\t2\t0\t1\t0\tlogs\n" \
        >>tmux-output-corpus/snapshot
    printf "C\t\$0\t1797461758\t1797461758\t80\t24\t/dev/pts/5\n" >>tmux-output-corpus/snapshot
    printf "S\t\$0\t1797461757\t1797461758\t0\tmain\nW\t\$0\t@0\t0\t1\t0\t0\tsh\nW\t\$0\t@1\t1\t0\t0\t0\tzoomed\n" \
        >tmux-output-corpus/panes
    printf "P\t\$0\t@0\t80\t24\t0\t%%0\t0\t0\t0\t40\t24\t1\tsh\nP\t\$0\t@0\t80\t24\t0\t%%1\t1\t41\t0\t39\t12\t0\tnvim\n" \
        >>tmux-output-corpus/panes
    printf "P\t\$0\t@0\t80\t24\t0\t%%2\t2\t41\t13\t39\t11\t0\tsh\nP\t\$0\t@1\t80\t24\t1\t%%3\t0\t0\t0\t80\t12\t0\tsh\n" \
        >>tmux-output-corpus/panes
    printf "P\t\$0\t@1\t80\t24\t1\t%%4\t1\t0\t0\t80\t24\t1\tsh\n" >>tmux-output-corpus/panes
    printf "S\t\$7\tit\047s ##(id)\n" >tmux-output-corpus/started-session
    printf "N\t\$1\t@2\t%%3\tw ##{x} \$(id);\n" >tmux-output-corpus/printed-pane
    printf "w x;" >tmux-output-corpus/name-ending-in-semicolon
    printf "a\134\134b \134033 \134\134\$HOME #(x) z\134303\134274rich\n" >tmux-output-corpus/escaped-name
    fuzz tmux-output

    # Private keys as the user pastes them (README section 13): what Shello reads of their text
    # before libssh does, and the PKCS #8 that libssh hands a key over in, as they ship, with the
    # target in one module.
    swiftc -sanitize=fuzzer,address -parse-as-library -O -g \
        /shello/Packages/ShelloKit/Sources/ShelloSSH/KeyImport/KeyText.swift \
        /shello/Packages/ShelloKit/Sources/ShelloSSH/KeyImport/PKCS8.swift \
        /shello/Fuzz/KeyText/FuzzTarget.swift \
        -o key-text

    # Seeds: the key fixtures, test keys of every format and type that ssh-keygen made, public ones
    # and refused ones included.
    mkdir -p key-text-corpus
    cp /shello/Packages/ShelloKit/Tests/KeyFixtures/Keys/* key-text-corpus/
    fuzz key-text

    # SOCKS5 as dynamic forwards serve it (README section 4): the server side of the handshake, as it
    # ships, with the target in one module.
    swiftc -sanitize=fuzzer,address -parse-as-library -O -g \
        /shello/Packages/ShelloKit/Sources/ShelloSSH/Forwards/SOCKS5.swift \
        /shello/Fuzz/SOCKS5/FuzzTarget.swift \
        -o socks5

    # Seeds: CONNECT to an IPv4 address, to a domain name with bytes for the destination after it, and
    # to an IPv6 address; a client that offers only a password; BIND; and a SOCKS4 request.
    mkdir -p socks5-corpus
    printf "\x05\x01\x00\x05\x01\x00\x01\x7f\x00\x00\x01\x00\x16" >socks5-corpus/ipv4
    printf "\x05\x02\x02\x00\x05\x01\x00\x03\x09localhost\x08\xaeSSH-2.0-x\r\n" >socks5-corpus/domain-name
    printf "\x05\x01\x00\x05\x01\x00\x04\x20\x01\x0d\xb8\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x01\x01\xbb" \
        >socks5-corpus/ipv6
    printf "\x05\x01\x02" >socks5-corpus/password-only
    printf "\x05\x01\x00\x05\x02\x00\x01\x00\x00\x00\x00\x00\x00" >socks5-corpus/bind
    printf "\x04\x01\x00\x50\x7f\x00\x00\x01\x00" >socks5-corpus/socks4
    fuzz socks5

    # The OpenSSH config file that hosts are imported from (README section 3): the parser, as it
    # ships, with the target in one module.
    swiftc -sanitize=fuzzer,address -parse-as-library -O -g \
        /shello/Packages/ShelloKit/Sources/ShelloSSH/OpenSSHFiles/OpenSSHConfig.swift \
        /shello/Fuzz/OpenSSHConfig/FuzzTarget.swift \
        -o openssh-config

    # Seeds: a config with an Include, a jump host, patterns with a negation, quotes, forwards of
    # each kind and a Match block; and one with = signs, a token, an escape and comments.
    mkdir -p openssh-config-corpus
    printf "%s\n" "Include ~/.ssh/config.d/*" "Host bastion b.example.com" "  HostName b.example.com" \
        "  User jump" "  Port 2222" "  IdentityFile \"~/.ssh/My Key\"" "Host web-* !web-old" \
        "  ProxyJump bastion,ssh://me@[fd00::1]:22" "  LocalForward [::1]:8080 [fd00::5]:80" \
        "  RemoteForward *:9000 localhost:3000" "  DynamicForward 1080" "Match host *.corp" "  User corp" \
        "Host *" "  User me" >openssh-config-corpus/config
    printf "%s\n" "hostname=%h.example.com # comment" "HOST a \"b c\"" "port = 22" "User a\\ b" \
        >openssh-config-corpus/equals
    fuzz openssh-config

    # The known_hosts file that trusted host keys are imported from (README section 3): the parser,
    # as it ships, with the target in one module.
    swiftc -sanitize=fuzzer,address -parse-as-library -O -g \
        /shello/Packages/ShelloKit/Sources/ShelloSSH/OpenSSHFiles/KnownHosts.swift \
        /shello/Fuzz/KnownHosts/FuzzTarget.swift \
        -o known-hosts

    # Seeds: plain names, a port, a hashed name, a marker, a wildcard and a negation, and keys of the
    # types Shello trusts: host key a of TestServers and the test keys of KnownHostsTests in ShelloSSHTests.
    mkdir -p known-hosts-corpus
    ed25519=AAAAC3NzaC1lZDI1NTE5AAAAIJFtpzQWVpf+aJ97q0dxz0/UukN2CIziag3hJj7pN6xi
    p256=AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBJcVD/qqXVD8k/bD6p3DsW9/gEYXmgGiRVYo8Wny0WptZE5hFW0VAH4tDUmab+IEPduH+gOLeo1UYdM2RRGvJzw=
    printf "%s\n" \
        "a.example.com,10.0.0.1 ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHgTJMsflS9c2SZNLqrNUxilEPdrI1trFCrvwBsv0BQ9" \
        "[nas.lan]:2222 ecdsa-sha2-nistp256 $p256 the NAS" \
        "|1|3UxmGYwopYVkXqT5fEFyxnSsMJI=|xQfSeaC8J+UDDeMPpuZ58ZzyVPs= ssh-ed25519 $ed25519" \
        "@cert-authority *.example.com ssh-ed25519 $ed25519" \
        "*.internal,!x.internal,db ssh-ed25519 $ed25519" \
        "# comment" >known-hosts-corpus/known_hosts
    fuzz known-hosts
'
