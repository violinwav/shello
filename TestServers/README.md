# Test servers

Disposable OpenSSH servers for Shello's integration and UI tests, so that nobody's own server is needed (docs/spec/STACK.md section 11). They run on this Mac's loopback only, on `localhost`:

| Port | Server | Key exchange Shello negotiates with it | tmux |
| --- | --- | --- | --- |
| 2222 | OpenSSH 10.3 (Alpine 3.24) | `mlkem768x25519-sha256` | 3.7c |
| 2223 | OpenSSH 9.6 (Ubuntu 24.04) | `sntrup761x25519-sha512@openssh.com` | 3.4 |
| 2224 | OpenSSH 10.3 with post-quantum key exchange off | `curve25519-sha256` | 3.7c |
| 2225 | OpenSSH 8.8 (Alpine 3.15), the oldest OpenSSH Shello supports (README section 4) | `curve25519-sha256` | none |
| 2226 | OpenSSH 10.3 with the NIST curves and Diffie-Hellman groups only, as a server in FIPS mode, which allows local forwards only (`AllowTcpForwarding local`), as a hardened server may | `ecdh-sha2-nistp256` | 3.7c |
| 2227 | OpenSSH 10.3 that allows one session channel a connection (`MaxSessions 1`), as a hardened server may: a tab's shell leaves no room for a hidden channel beside it | `mlkem768x25519-sha256` | 3.7c |

Everything here is a test fixture and public: the users, the password, the one-time code's secret and every key in `keys/`. Never use them anywhere else.

## Start them

With Docker Desktop running:

```sh
TestServers/ssh-server.sh
```

The script builds the images, starts the six servers and waits until each greets:

```
Test server on 127.0.0.1:2222, host key a: SSH-2.0-OpenSSH_10.3
Test server on 127.0.0.1:2223, host key a: SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.20
Test server on 127.0.0.1:2224, host key a, post-quantum key exchange off: SSH-2.0-OpenSSH_10.3
Test server on 127.0.0.1:2225, host key a: SSH-2.0-OpenSSH_8.8
Test server on 127.0.0.1:2226, host key a, NIST curves and Diffie-Hellman groups only, local forwards only: SSH-2.0-OpenSSH_10.3
Test server on 127.0.0.1:2227, host key a, one session a connection: SSH-2.0-OpenSSH_10.3
```

| Command | What it does |
| --- | --- |
| `TestServers/ssh-server.sh` | Builds the images and starts the servers with host key a, replacing those that run already |
| `TestServers/ssh-server.sh --host-key b` | The same with host key b: to a client that trusted key a, each server's host key changed |
| `TestServers/ssh-server.sh status` | Says which servers run, and with which host key |
| `TestServers/ssh-server.sh stop` | Stops and removes the containers |

Each image is pinned by the digest of its multi-platform image, and takes its packages from a branch that only takes fixes, or no longer changes:

- OpenSSH 10: Alpine 3.24 with Alpine's `openssh-server` package (OpenSSH 10.3). Port 2224 runs the same image with `KexAlgorithms` limited to OpenSSH's classical defaults, port 2226 with those without curve25519 (`entrypoint.sh`, `KEX=classical` and `KEX=nist`), and with local forwards only (`TCP_FORWARDING=local`). Port 2227 runs it with `MaxSessions 1` (`MAX_SESSIONS=1`).
- OpenSSH 9: Ubuntu 24.04 with Ubuntu's `openssh-server` package (OpenSSH 9.6).
- OpenSSH 8.8: Alpine 3.15, past its end of support, with Alpine's `openssh-server` package (OpenSSH 8.8p1). OpenSSH 8.8 has `sntrup761x25519-sha512@openssh.com` but offers it only when configured to, which 9.0 changed, so Shello negotiates `curve25519-sha256` with it.

tmux, for auto-attach (README section 8), is pinned in the images that have it: Alpine 3.24's `tmux~3.7c`, which takes the branch's rebuilds of 3.7c and nothing newer, and Ubuntu 24.04's `tmux=3.4-1build1`, the version it released with, which stays in its archive. The OpenSSH 8.8 server has no tmux on purpose: it is the server without tmux, where auto-attach falls back to a plain shell.

OpenSSH 9.8 and later refuse an address for a while once its connections fail to sign in, or close before they try (`PerSourcePenalties`). Every test connects from the same address, many of them failing on purpose, so the OpenSSH 10 servers turn that off (`PER_SOURCE_PENALTIES=off`). OpenSSH 9.6 and 8.8 have no such penalties.

## Jump hosts

Each server is a jump host for the others, as OpenSSH's `ProxyJump` uses one (README section 3), and the far end of Shello's port forwards (README section 4): every sshd allows TCP forwarding (`AllowTcpForwarding yes`, written out because Alpine's own `sshd_config` turns it off), except that the one on port 2226 allows local forwards only (`AllowTcpForwarding local`): it opens tunnels, as a jump host does, and refuses remote forwards, which the tests of a refused remote forward ask it for. The Docker servers share a Docker network of their own, `shello-test`, which `ssh-server.sh` creates and `stop` removes, so that each reaches the others by container name, on port 22. Docker's default bridge resolves no names. This Mac's own sshd (below) reaches its other ports on the loopback.

| Server, as a jump host reaches it | In Docker | This Mac's sshd |
| --- | --- | --- |
| OpenSSH 10.3 | `shello-test-openssh`, port 22 | `127.0.0.1`, port 2222 |
| OpenSSH 9.6 | `shello-test-openssh9`, port 22 | none |
| OpenSSH 10.3 without post-quantum key exchange | `shello-test-openssh-classical`, port 22 | `127.0.0.1`, port 2224 |
| OpenSSH 8.8 | `shello-test-openssh8`, port 22 | none |
| OpenSSH 10.3 with the NIST curves only | `shello-test-openssh-nist`, port 22 | `127.0.0.1`, port 2226 |

So a route from this Mac to port 2224 through port 2222 is, in Shello, a host `localhost` port 2222 as the jump host, and a host behind it at `shello-test-openssh-classical` port 22 in Docker, or `127.0.0.1` port 2224 with this Mac's sshd. Each presents host key a, which Shello trusts under each hop's own server. From the Mac's terminal, with OpenSSH: `ssh -o ProxyCommand='ssh -p 2222 -W %h:%p shello@localhost' shello@shello-test-openssh-classical`. Servers started before the network existed have to be started again with `ssh-server.sh`.

## Key exchange names

OpenSSH before 9.9 knows `sntrup761x25519-sha512` only as `sntrup761x25519-sha512@openssh.com`, the vendor name it had before IANA assigned it one; 9.0 made it the default. OpenSSH 9.9 added the IANA name and `mlkem768x25519-sha256`, and 10.0 made `mlkem768x25519-sha256` the default ([release notes](https://www.openssh.org/releasenotes.html)). libssh 0.12.2 knows both names of sntrup and reports the one it negotiated, so Shello's algorithm policy (`Packages/ShelloKit/Sources/ShelloSSH/Resources/AlgorithmPolicy.json`) offers both: offered only the standard name, the OpenSSH 9.6 server falls back to `curve25519-sha256`. Debian 12's OpenSSH 9.2 would not show this, because Debian added the standard name to it.

## Sign in

| | |
| --- | --- |
| Server | `localhost`, port 2222, 2223, 2224, 2225, 2226 or 2227 |
| User | `shello`; on the Alpine servers (2222, 2224, 2225, 2226 and 2227) also `shello-otp` and `shello-2fa` |
| Password | `shello-test-password`, for every user |
| SSH key | `keys/client_ed25519` (Ed25519), for `shello` and `shello-2fa`; `keys/client_ed25519_encrypted` is the same key with the passphrase `shello-test-passphrase` |
| Imported keys | The keys the tests import, Ed25519, ECDSA P-256 and P-384, and RSA 3072, for `shello`: their private keys are in `Packages/ShelloKit/Tests/KeyFixtures/Keys`, made by its `make-fixtures.sh`, and their public keys in `keys/import_fixtures.pub` |
| One-time code | TOTP (RFC 6238, six digits every 30 seconds) of the secret `SHELLOTESTSECRET`, for `shello-otp` and `shello-2fa`: `oathtool --totp -b SHELLOTESTSECRET` prints the current one |
| Host key a | `SHA256:lgFemmffoQcpnsIrUqaSgDH/p2JSkANqAb3Qm8/avRY` (ED25519) |
| Host key b | `SHA256:vRTlNPuThVvvrnjbeKgZ/H5Ud52Nq2MKVToLDK4pofI` (ED25519) |

The Alpine servers ask keyboard-interactive questions through PAM (`openssh/pam-sshd`), one question a round:

| User | Signs in with |
| --- | --- |
| `shello` | Its password or its key; keyboard-interactive asks `Password:`, the answer hidden |
| `shello-otp` | Keyboard-interactive: `Password:`, then `Verification code:`, the code shown as it is typed. Its password alone is refused. |
| `shello-2fa` | Its key, then keyboard-interactive: `Verification code:` (`openssh/sshd_config.two-factor`), as a server with two-factor sign-in |

The shell's first line, the message of the day, is `Shello test server`, and on ports 2222, 2224, 2225, 2226 and 2227 the prompt is `shello-test:~$`. The UI tests look for both.

From the Mac's terminal: `ssh -p 2222 shello@localhost`. Git does not keep a key's file mode, so make a copy readable only by you before `ssh -i` takes it.

In Shello: add a host with the address `localhost`, port 2222, user `shello` and the method Password, with the password above. Connect asks to trust host key a; its fingerprint is in the table. The terminal's Connection button then shows the key exchange, post-quantum or classical; ports 2223 and 2224 show the others. To see a changed host key blocked, restart the servers with `--host-key b` and connect again; the block sheet then replaces the trusted key. With the method Keyboard-Interactive and the user `shello-otp`, Shello asks the password, then the one-time code. With Attach tmux session on, the tab attaches the tmux session `main`, or starts it, and comes back to it after a reconnect; on port 2225, which has no tmux, the terminal says so and the tab runs a plain shell. tmux Sessions, in the host's menu or details or the Connection sheet, lists the server's tmux sessions; on port 2227 it lists them over a connection of its own while a tab is connected.

## Without Docker

`TestServers/local-sshd.sh` runs this Mac's own `/usr/sbin/sshd` as you, unprivileged, with host key a: on port 2222 with OpenSSH's defaults, on port 2224 with post-quantum key exchange off, on port 2226 with the NIST curves and Diffie-Hellman groups only, and local forwards only, and on port 2227 with one session a connection (`MaxSessions 1`), as in Docker. It lets only you in, with `keys/client_ed25519` and the imported keys of `keys/import_fixtures.pub`: an unprivileged sshd cannot check passwords, nor ask keyboard-interactive questions. There is no OpenSSH 9 or 8.8 without Docker. `TestServers/local-sshd.sh stop` stops all four. CI runs it, because GitHub's macOS runners have no Docker.

Installing an SSH key on a host writes to `~/.ssh/authorized_keys`, which on port 2222 is your own. So the tests that install keys use port 2224 only, in Docker too: there `~` is the servers' own home directory (below), and ports 2224 and 2226 also let in the keys installed in its `~/.ssh/authorized_keys`, which `local-sshd.sh` empties each time it starts.

tmux: the servers on ports 2222 and 2227 put this Mac's tmux, if it has one (`brew install tmux`), on the `PATH` a command gets, which sshd's default `/usr/bin:/bin:/usr/sbin:/sbin` leaves out, as a Linux server's `/usr/bin` has it. Ports 2224 and 2226 leave it out, as servers without tmux, and give the shell an empty home directory of the servers' own: macOS's bash reads `~/.bashrc` even for a command that sshd runs, and on GitHub's runner that file puts Homebrew on the `PATH`. The tmux they start keeps its socket in the servers' own directory (`TMUX_TMPDIR`), apart from your own tmux sessions, and `stop` ends it. Without tmux on the Mac, the tmux tests skip. GitHub's macOS runner image has no tmux either, so CI installs it with Homebrew first.

The tests need to know the user then. Pass it on through xcodebuild, which hands `TEST_RUNNER_`-prefixed variables to the tests without the prefix:

```sh
TestServers/local-sshd.sh
TEST_RUNNER_SHELLO_TEST_SERVER_USER=$(id -un) xcodebuild test -project Shello.xcodeproj -scheme Shello \
  -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.5' -skipPackagePluginValidation
```

With `SHELLO_TEST_SERVER_USER` set, the tests that sign in with a password or keyboard-interactive skip.

## The tests that use them

- `ShelloSSHTests` (`ConnectionTests`): the socketpair bridge, signing in with a password and an imported key, commands, a shell, and two connections at once, on port 2222.
- `ShelloSSHTests` (`KeyExchangeTests`): the key exchange libssh negotiates with each server, the classical ones without curve25519 each on its own, the ciphers and MACs, and the server's banner.
- `ShelloSSHTests` (`KeyboardInteractiveTests`, `AgentAuthenticationTests`): keyboard-interactive sign-in, on ports 2222 and 2225, and signing in through an SSH agent, with a stand-in agent.
- `ShelloSSHTests` (`TunnelTests`): tunnels through the server on port 2222, both ways and their ends, and connections through one and two jump hosts, to the servers on ports 2224 and 2226 as the one before reaches them, with ten megabytes from the far server and four to it, and a jump host that ends.
- `ShelloSSHTests` (`ForwardTests`): port forwards over a connection to port 2222, to the server's own sshd as the server reaches it: a local forward, and a dynamic forward that a SOCKS5 client in the test asks for it by IP address and by the name `localhost`, which the server resolves; a port nothing listens on, refused; and fifty megabytes through a local forward, counted by `seq` in a shell over an SSH connection through the forward, with the process's memory measured.
- `ShelloCoreTests` (`HostConnectorTests`, `SignInTests`): the first connection's trust question, a trusted key, a changed one and its replacement; signing in with the SSH key through Shello's SSH agent, keyboard-interactive with the one-time codes, and two-factor sign-in, on ports 2222 and 2225.
- `ShelloCoreTests` (`TmuxIntegrationTests`): tmux auto-attach, which attaches the same tmux session, with what ran in it, after a dropped connection, on port 2222; the plain shell of a server without tmux, on port 2225 in Docker or 2224 with this Mac's sshd; and the tmux parsers on what tmux 3.7c and 3.4 print, on ports 2222 and 2223. Each test leaves no tmux session behind.
- `ShelloCoreTests` (`TmuxBrowserIntegrationTests`): the tmux browser, which lists a session with three windows, one that rang the bell, attached by a tab, and one whose name has quotes, `;`, `$()`, `#()` and non-ASCII, over the tab's connection on port 2222; over its own connection through a jump host, port 2224 to 2222, which closes once the browser stops; and over its own connection while a tab is connected to port 2227, which allows one session a connection. On port 2227, tabs also auto-attach and attach a chosen session time after time: there, OpenSSH can refuse a channel opened right after another closed, which a tab asks for again. A tab attaches the oddly named session by its identifier, reattaches it after the network drops through `FaultyProxy`, and a restored tab starts it again; nothing in the name runs. A name with a `$` that tmux 3.4 lists escaped is attached by its identifier on ports 2222 and 2223.
- `ShelloCoreTests` (`TmuxPaneMapIntegrationTests`): the pane map's listing of a window split three ways, one pane running `sleep`, and of a zoomed window, on ports 2222 and 2223 (tmux 3.7c and 3.4); and a pane selected over the browser's own connection on port 2222, which `display-message -p` confirms, then a pane moved to another window and one closed, which select nothing.
- `ShelloCoreTests` (`TmuxActionIntegrationTests`): the tmux actions, each through a browser of its own connection on ports 2222 and 2223 (tmux 3.7c and 3.4) and checked in tmux's lists on a channel of the test's own: a new session, a new window and renames of both to names with quotes, `;`, `$()`, `#{…}`, `#()`, non-ASCII and a `;` or `\;` at the end, kept exactly and running nothing; splits right and down; select window and pane without attaching; kills of a pane, a window and the session, and each again once gone, which does nothing. On port 2222: a new session under a taken name, refused in tmux's words; and two clients attached over SSH with a terminal, as `ssh -t host tmux attach` attaches, one detached, then the other with Detach All, while a client checked against another session is left alone.
- `ShelloCoreTests` (`ImportedKeySignInTests`, `KeyInstallTests`): signing in with an imported key of each type, on port 2222, and with RSA on port 2225, OpenSSH 8.8; installing a key on a host, once, then signing in with it, on port 2224.
- `ShelloSSHTests` (`RemoteForwardTests`): remote forwards over a connection to port 2222: the server listens on a port of its loopback, and a second connection of the test reaches that port from the server, over a tunnel, which comes back to a listener the test runs on this Mac; a remote forward asked for while a keepalive waits; a port another connection's forward has, a port below 1024, and the server on port 2226, which allows local forwards only, each refused; a destination nothing listens on, which closes that connection only; fifty mebibytes from the listener on the Mac through a remote forward, with the process's memory measured; and a connection that closes, which ends the server's listening.
- `ShelloCoreTests` (`ForwardIntegrationTests`): a tab's local forward to the host's own sshd, directly and through a jump host, port 2222 to 2223 in Docker, whose OpenSSH 9.6 banner shows that the destination is reached from the host, or to 2224 with this Mac's sshd; and a forward that stops while the tab reconnects through `FaultyProxy`, then listens again. A tab's remote forward to a listener on this Mac, beside one on port 22, which the server refuses to the test user, and through a jump host, where the host behind it listens, port 2223 in Docker, and the jump host does not; and a remote forward that the tab requests again once it reconnected through `FaultyProxy`.
- `ShelloCoreTests` (`JumpHostIntegrationTests`): tabs through one jump host, port 2222 to 2224, and two, to 2226 too, trusting each hop's host key; a changed host key on the jump host; a password, keyboard-interactive and an SSH key on one route, in Docker only; and a first hop through `FaultyProxy` to port 2224 that drops, after which the tab reconnects the route to port 2222, which has tmux, and reattaches its tmux session.
- `ShelloFeaturesTests` (`SignInPromptTests`): the terminal's sign-in sheet, on port 2222.
- `ShelloUITests/ConnectionTests`: the trust sheet, the changed host key sheet and its replacement, sign-in with a password, the SSH key and keyboard-interactive to the shell, and the Connection sheet, post-quantum on port 2222 and classical on port 2224.
- `ShelloUITests/ImportedKeyTests`: installing a key on a host over a tab's connection, on port 2224.
- `ShelloUITests/TmuxBrowserTests`: a session the test starts on port 2222, listed in the tmux browser opened from the host list, attached in a new tab; and the browser from a tab's Connection sheet. CI runs it in the `ui-extra` job, which installs tmux and starts this Mac's sshd for it.
- `ShelloUITests/TmuxPaneMapTests`: a session the test starts and splits in two on port 2222, whose pane map opens from the tmux browser; a tap on the second pane attaches the session in a new tab whose tmux status line shows that pane active. CI runs it in the `ui-extra` job too.
- `ShelloUITests/TmuxActionsTests`: through the tmux browser on port 2222, New Session refuses a name starting with a hyphen and starts one under a good name, attached in a new tab; from that tab's Connection sheet, the session is renamed to a name with a space, `#` and `;`, its pane map splits its pane right and kills the new pane after asking, and Kill Session asks, keeps the session on Cancel and ends it on Kill Session. Each step is checked in what the browser lists. CI runs it in the `ui-extra` job too.
- `ShelloUITests/JumpHostTests`: a host behind a jump host set up in the host editor, port 2222 to 2224, connected to the shell.
- `ShelloUITests/OpenSSHImportTests`: the same route imported from an OpenSSH config file and a known_hosts file that the test writes to the simulator's On My iPhone, with host key a for both hops, the second under a hashed name; the imported host connects to the shell without a trust question. CI runs it in the `ui-files` job, which starts this Mac's sshd for it.
- `ShelloUITests/PortForwardTests`: a host with port forwards set up in the host editor, connected on port 2222, whose Connection sheet lists one forward that listens, through which the test reads the sshd's banner, one whose port the test already has, and one that is off. Another host has a remote forward to a listener the test runs on this Mac, one on port 22, which the server refuses, and a local forward to the remote forward's port on the server: a connection to the local forward goes to the server and back through the remote forward to the test's listener.

They check that a server greets on its port, and skip with a message that points here when none does. Each needs a fresh connection, and the server's default `MaxStartups` would drop some of many at once, so the test servers raise it.

## Files

| File | What it is |
| --- | --- |
| `ssh-server.sh` | Starts, stops and checks the Docker servers, on their network `shello-test` |
| `openssh/Dockerfile` | The OpenSSH 10 image; build context is `TestServers/` |
| `openssh9/Dockerfile` | The OpenSSH 9 image, with `openssh/sshd_config` and `openssh/entrypoint.sh` |
| `openssh8/Dockerfile` | The OpenSSH 8.8 image, with the OpenSSH 10 image's files |
| `openssh/sshd_config` | sshd's settings |
| `openssh/sshd_config.two-factor` | The settings the Alpine images add for `shello-2fa`: its key, then keyboard-interactive |
| `openssh/pam-sshd` | PAM on the Alpine images: the password, the one-time code, or both, as each user signs in |
| `openssh/google_authenticator` | The one-time code's secret, for `pam_google_authenticator` |
| `openssh/entrypoint.sh` | Starts sshd with host key a or b, as `HOST_KEY` says, the key exchanges `KEX` names, keyboard-interactive through PAM as `KEYBOARD_INTERACTIVE` says, without per-source penalties as `PER_SOURCE_PENALTIES` says, with local forwards only as `TCP_FORWARDING` says, and with one session a connection as `MAX_SESSIONS` says |
| `local-sshd.sh` | This Mac's own sshd as the test servers on ports 2222, 2224, 2226 and 2227 |
| `keys/` | The host keys a and b, and the client key, made with `ssh-keygen -t ed25519` for these tests only; `import_fixtures.pub`, the public keys of the keys the tests import |

To move to a newer image, take the digest that `docker buildx imagetools inspect alpine:3.24` (or `ubuntu:24.04`, or `alpine:3.15`) prints for the image index and put it in the Dockerfile's `FROM` line.
