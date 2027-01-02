<img src="doc/shystemd-icon.svg" alt="Shystemd" width="128" align="right">

# Shystemd

Shystemd is a lightweight partial replacement for `systemctl` and `journalctl`, written largely in GNU
Bash and GNU Make, and built on the `daemon` program by raf *<raf@raf.org>*. It runs ordinary systemd
unit files on systems where systemd is not PID 1: containers, CI jobs, sandboxes, chroots, and
directories of their own.

If you have seen this message, shystemd is for you:

```
System has not been booted with systemd as init system (PID 1). Can't operate.
Failed to connect to bus: Host is down
```

Copyright (c) 2022-2026 Distributive Corp. (formerly Kings Distributed Systems).
Released under the terms of the MIT License.

## Getting Started, the tldr; version
```bash
git clone https://github.com/wesgarland/shystemd
cd shystemd
sudo ./install.sh
# Add/edit your /etc/systemd/system files
sudo systemctl daemon-reload
sudo systemctl start myservice
```
**Note:** the installer will not make symlinks to overwrite "real" systemd resources. To run shystemd
alongside systemd, use `shystemctl` and `jhournalctl`.

**Warning:** *this is alpha software. It needs root access to install system-wide. It can break things.
If you don't understand this warning, please ask your system administrator for help.*

## Rationale
At Distributive, we use systemd to manage many processes on our servers, and our systemd unit files
are machine-generated from another set of config files. We wanted to test our platform in a variety
of production-like environments, and full testing includes start/stop operation via `systemctl`. Our
test environments include:
 - Docker containers, especially in GitLab CI
 - directories on the local filesystem where we set an alternate root via environment variables
 - chroot jails on developer machines
 - Claude containers: the sandboxes Claude (claude.ai, Claude Code) runs commands in, where systemd
   is installed but is not PID 1

## Use cases
- **AI agent sandboxes.** Claude containers, and most other coding-agent and devcontainer
  environments, are containers without a running systemd. With shystemd an agent can install a
  package, start its services with `systemctl` exactly as the documentation says, and read their
  logs with `journalctl`.
- **Testing packages and installers in CI.** A `.deb` or `.rpm` whose maintainer scripts call
  `systemctl daemon-reload` and `systemctl start` can be installed and exercised in a plain Docker
  CI job, without a privileged container or systemd-in-Docker tricks.
- **Many copies of a stack on one machine.** With `SHYSTEMD_PREFIX`, every test run gets its own
  tree of units, pid files and logs, so several independent copies of a multi-service system can run
  side by side as an ordinary user, and be destroyed with one command.
- **Running Linux unit files on macOS.** The same unit files a server uses can start services on a
  developer's Mac.
- **WSL and other systems without systemd.** WSL distributions with systemd turned off, minimal
  container images, and chroots can use the unit files that ship with software.

## Compared with docker-systemctl-replacement
[docker-systemctl-replacement](https://github.com/gdraheim/docker-systemctl-replacement) is the
best-known tool for the same problem: a single Python 3 script, EUPL-licensed. Choose by what you
need:

- **Commands and directives:** both cover the service commands installers, scripts and people
  checking on a service use (start, stop, reload, status, show, mask, list-dependencies and the
  like), drop-ins and the common `Exec*` directives. It also has `preset`,
  `get-default`/`set-default`, user units (`--user`), SysV `init.d` scripts, timeouts and the finer
  `Restart=` values. Shystemd also has `ExecCondition=`, `edit`, `whoami` and `UMask=`, and honours
  `RootDirectory=`, which it ignores.
- **Logs:** its `journalctl3.py` shows one unit's log (`-u`, `-f`, `-n`). Shystemd's `jhournalctl`
  merges several units' logs by time and supports `--since`, `--until` and `--grep`.
- **Dependencies:** it starts units one after another, ordered by `After=`. Shystemd turns `After=`
  and `WantedBy=` into a make dependency graph and starts independent units in parallel.
- **PID 1:** it can be a container's init, starting enabled services and reaping zombies.
  Shystemd cannot.
- **CI where production runs systemd:** shystemd was built for this. Each test run can install
  its own tree with `SHYSTEMD_PREFIX`, so several copies of a stack run side by side as an
  ordinary user; settings are injected from the environment without editing the production unit
  files; units are supervised and restarted by `daemon`, and their output kept in per-unit logs
  that CI can save as artifacts; and it needs only bash, make and `daemon`, not Python, in the
  image.

## Installing
Clone the repository, and `sudo shystemd/install.sh`. If your environment does not have a copy of
systemd installed, symlinks will be made for `systemctl` and `journalctl`. The installer writes in
the usual LSB locations (`/bin`, `/etc`, `/usr/lib` etc) by default, except on macOS where it
installs into `/usr/local`.

The installer will not overwrite an existing systemd configuration. You can specify an alternate
root via the `SHYSTEMD_PREFIX` environment variable.

### Prerequisites
- UNIX-like Operating System
- Bash 3.2 or better
- GNU Make 3.81 or better
- daemon 0.6 or better
	- Ubuntu: `sudo apt-get install daemon`
	- Mac Homebrew: `brew install daemon`
	- Source Code: https://github.com/raforg/daemon
- typical OS utilities, usually part of default install on macOS, Ubuntu, etc (the bash 3.2, make 3.81
  and BSD tools which macOS has are enough)
	- pkill (procps package)
	- grep
	- sed
	- touch
	- date
	- etc

#### Extras for jhournalctl
- working C compiler

## Examples

A system-wide install in a container whose `systemctl` is systemd's (Debian and Ubuntu). Move
systemd's commands aside so that shystemd's take their place, and so that upgrading systemd does not
put them back:
```bash
sudo apt-get install -y daemon make gcc procps
git clone https://github.com/wesgarland/shystemd
sudo dpkg-divert --rename --add /usr/bin/systemctl
sudo dpkg-divert --rename --add /usr/bin/journalctl
cd shystemd && sudo ./install.sh
```

A unit file, `/etc/systemd/system/hello.service`:
```ini
[Unit]
Description=Hello, world

[Service]
Type=simple
User=nobody
WorkingDirectory=/tmp
Environment=TZ=UTC
ExecStart=/bin/sh -c 'while true; do date; sleep 5; done'
Restart=always
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
```

Run it and read its output:
```bash
sudo systemctl daemon-reload
sudo systemctl start hello
systemctl status hello
systemctl is-active hello && echo running
systemctl list-units
sudo systemctl kill -s HUP hello
journalctl -u hello -n 20
journalctl -u hello -f
sudo systemctl restart hello
sudo systemctl stop hello
```

A private install in a directory, as an ordinary user, the way a test harness uses it:
```bash
export SHYSTEMD_PREFIX=$HOME/test-root
./install.sh
mkdir -p $SHYSTEMD_PREFIX/etc/systemd/system
cp hello.service $SHYSTEMD_PREFIX/etc/systemd/system/
$SHYSTEMD_PREFIX/bin/shystemctl daemon-reload
$SHYSTEMD_PREFIX/bin/shystemctl start hello
$SHYSTEMD_PREFIX/bin/shystemctl show-config hello   # what shystemd will run
$SHYSTEMD_PREFIX/bin/shystemctl destroy             # kill everything this install started
```

One `Environment=` setting can hold several assignments, separated by spaces. An assignment whose
value has spaces in it needs quotes, as in systemd:
```ini
Environment=TZ=UTC LANG=C
Environment="NODE_OPTIONS=--use-system-ca --max-old-space-size=4096"
```

Settings can be added to every unit from the environment, without editing the unit files (see
Environment Variables). The value is the same as in a unit file, including its quotes:
```bash
Service_Environment="TZ=America/Toronto" systemctl start hello
Service_Environment='"GREETING=Hello, world" TZ=UTC' systemctl start hello
```

Settings can also come from files, as packages and installers usually supply them. Add to the
`[Service]` section:
```ini
EnvironmentFile=/etc/hello/hello.env
EnvironmentFile=-/etc/default/hello
```
`/etc/hello/hello.env` must exist or the unit does not start; `/etc/default/hello` is skipped when
it is missing. Each file holds `NAME=value` lines; blank lines and lines starting with `#` or `;`
are ignored, quotes around a value are removed, and a line ending in `\` continues on the next.
Values from files override `Environment=`, and can be used in `ExecStart` as `$NAME`.

## Status
This product is lightly tested and should not be used for production work, or on any machine which
contains critical information. There are semantic differences between `shystemctl` and `systemctl`,
however they are relatively minor.

### Supported
- System services (`/etc/systemd/system/*.service`)
- The systemctl commands below
- The common journalctl options below

### Not Supported
- SVR4-style init.d (coming?)
- User Login services (`/etc/systemd/user`)
- socket, timer, path and mount units
- dbus messaging

### Major Semantic Differences
- `systemctl` uses a graphical authentication frontend to ask for passwords; `shystemctl` uses `sudo`.
- `PrivateTmp` support in `shystemd` doesn't really work as expected; it just makes and cleans up an
  extra `$TMPDIR`.
- `systemctl` can send logs to syslog and the journal; `shystemctl` can only send to one or the
  other.
- `enable` makes the links that systemd's does and `is-enabled` reports them, but there is no boot to
  start the units at. There are no presets.
- Whether a unit `failed` is read from its log, except for `Type=oneshot`. A unit whose
  `StandardOutput` is `syslog`, or whose type is `forking`, is `inactive` once its process has exited,
  whatever the exit status was.
- `Type=exec`, `idle` and `notify` run as `simple`: the unit counts as started once launched.
- A `Type=oneshot` unit whose command fails makes `start` fail, as under systemd.
- Shystemd keeps units in one directory, so `mask` moves the unit file aside to
  `<unit>.service.masked` before linking the name to `/dev/null`; `unmask` moves it back.
- Units start with `SIGHUP` at its default disposition only where `env` is GNU coreutils 8.31 or
  later; elsewhere (macOS) they inherit `daemon`'s ignored `SIGHUP`, which shell scripts cannot
  trap.
- `$VAR` and `${VAR}` in `ExecStart` are expanded by the shell, from `Environment=` and
  `EnvironmentFile=`. Unlike systemd, `${VAR}` is split into words like `$VAR` unless quoted, and
  `$$` is the shell's process id rather than a literal `$`.
- Quotes and escape sequences in `Environment=` work as they do in systemd, but a unit with an
  invalid escape sequence or an unfinished quote does not start; systemd ignores that setting and
  starts the unit.
- `$NAME`, `${NAME}` and a leading `~` in the values of `Environment=` are expanded; systemd leaves
  them as they are.
- An empty `Environment=` does not discard the settings before it.

### Naming units
A `UNIT` argument means what it means to `systemctl`:
- `.service` is added to a name without a unit suffix. Names with another suffix (`.timer`, `.socket`)
  are units which shystemd does not have.
- An argument containing `*`, `?` or `[` is a pattern. It is matched against whole names, suffix
  included, of the units in use: those which are active, activating or failed. Quote it, so that the
  shell does not expand it first. `stop 'dcp-*'` stops `dcp-a.service` and `dcp-b.service`; `stop 'dcp-?'`
  stops nothing, because of the `.service`; `start 'dcp-*'` starts nothing which is stopped.
- A pattern matching nothing is not an error, except to `is-active` and `is-failed`.
- A backslash in a pattern is an ordinary character, and so are braces.
- `enable`, `disable`, `reenable`, `mask`, `unmask`, `is-enabled` and `edit` do not take patterns.
- `--state` and `--failed` limit the units which a pattern matches, and the ones listed.
- `list-unit-files` matches its patterns against the unit files. `list-units` shows units in use, and
  with `--all` every unit.
- `status` also takes the process id of one of a unit's processes, and `enable` the path of a unit file.
- `name@instance` is an instance of the template `name@.service`, with its own process, state and log.

A unit file which appears after the last `daemon-reload` is read when it is first needed. A changed one
is read again by `daemon-reload` only.

### Exit codes
Every command has the exit code that `systemctl` has in the same situation, so that a script behaves
the same way with either:

Situation                                             | Exit code
|:----------------------------------------------------|:-------------
start, stop, restart or reload of a unit which does not exist | 5
start of a unit which fails, or is masked             | 1
reload of a unit without `ExecReload=`                | 3
is-active: none of the units is active                | 3, or 4 if none of them exists
is-failed: none of the units is failed                | 1, or 4 if none of them exists
status: a unit is not active                          | 3
status: a unit does not exist                         | 4
is-enabled: no unit is enabled or static              | 1, or 4 if none of them exists
cat, kill, enable, disable or reset-failed of a unit which does not exist | 1
unknown command or option, or no units named          | 1

With several units, the ones which can be acted on are, and the exit code reports the failure. A unit
whose `ConditionPathExists=` is not met is skipped, which is a success.

### shystemctl commands
Command                | Description
|:---------------------|:-------------
daemon-reload          | Parse the unit files so that they can be used by other commands.
start UNIT...       | Start (activate) one or more units specified on the command line.
stop UNIT...        | Stop (deactivate) one or more units specified on the command line.
restart UNIT...     | Stop and then start one or more units. Units not running yet are started.
try-restart UNIT... | Restart the units that are running; leave the others alone.
reload UNIT...      | Run each unit's `ExecReload=`, with `$MAINPID` set.
reload-or-restart UNIT... | Reload the units that have `ExecReload=`; restart (or start) the others.
try-reload-or-restart UNIT... | `reload-or-restart`, for the units that are running.
show [-p NAME] [--value] UNIT... | Print unit properties as `Key=Value` lines; `-P NAME` is `--value -p NAME`.
mask [--now] UNIT... | Make units impossible to start; `--now` also stops them.
unmask UNIT...      | Undo `mask`.
status UNIT...      | Show each unit's state, main process and last 10 log lines; exits 3 if any is not active.
is-failed [UNIT...]    | Print each unit's state (nothing with `-q`); succeeds if any is failed. Without units, asks about all of them.
is-active UNIT...   | Print `active` or `inactive` for each unit (nothing with `-q`); succeeds if any is active.
kill [-s SIGNAL] UNIT... | Send a signal (default `TERM`) to each unit's processes.
cat UNIT...         | Show the unit files.
edit --full UNIT... | Edit the unit files in `$SYSTEMD_EDITOR`, `$EDITOR`, `$VISUAL` or `vi`, then reload them.
whoami [PID...]        | Print the unit a process (default: the caller) belongs to.
list-units [PATTERN]   | List the active and failed units, with their state; `--all` adds the others, `--state=` and `--failed` select.
list-unit-files [PATTERN] | List the unit files, and whether each is enabled.
list-dependencies [--after\|--before] [UNIT] | Show the tree of units a unit (default `multi-user.target`) depends on or is ordered with.
is-enabled UNIT...     | Print `enabled`, `disabled`, `indirect`, `static` or `masked` for each unit (nothing with `-q`); fails if all are disabled or masked.
enable, disable, reenable [--now] UNIT... | Make or remove the links in the `.wants` directories of the unit's `WantedBy=` targets; with `--now`, also start, stop or try-restart the units.
reset-failed [UNIT...] | Forget that units failed.
show-config UNIT... | *extension* - dump configuration information to console.
destroy                | *extension* - kill every process this install started; for cleaning up test environments.
help                   | List the available commands.

Options may come before or after the command, as with `systemctl`. `--type=service` is accepted;
any other type is refused. The listings take `--no-legend` (no header or legend) and `--plain`
(no marker column or tree lines), A unit whose process has exited and
which `daemon` is about to restart shows as `activating auto-restart`. `shystemctl` exits with the
command's status, so a failed `start` or `stop` fails the caller.

### jhournalctl options
Option                       | Description
|:---------------------------|:-------------
-u, --unit=UNIT              | Show logs from the specified unit; may be repeated
-f, --follow                 | Follow the journal
-n, --lines=N                | Number of journal entries to show
-S, --since=DATE             | Show entries not older than the specified date
-U, --until=DATE             | Show entries not newer than the specified date
-g, --grep=PATTERN           | Show entries matching PATTERN
-e, --pager-end              | Jump to the end in the pager
--no-pager                   | Do not pipe output into a pager
-q, --quiet                  | Suppress informational messages

### Unit files
- `WantedBy` and `After` dependencies are supported and can be resolved in parallel
- template units (`name@.service`) are supported
- %-based specifiers are supported
- drop-ins: `<unit>.service.d/*.conf` files are read after the unit file, in name order. A
  directive given again replaces the earlier value, except list directives (`Environment`,
  `EnvironmentFile`, `After`, `Wants`, `Requires`, `WantedBy`, `Exec*` commands and the like),
  which add to it; an empty assignment such as `ExecStartPost=` empties a list.
- the output of `ExecStartPre=`, `ExecStop=` and the other `Exec*` commands goes to the unit's log,
  as does the unit's own

### Supported directives

Section     | Directive               | Notes
|:----------|:------------------------|:------
[Unit]      | Description             |
[Unit]      | After                   |
[Unit]      | Wants, Requires         | shown by `list-dependencies`; they do not start the units named
[Unit]      | ConditionPathExists     | including `!`
[Unit]      | StartLimitIntervalSec   | delay between restarts
[Service]   | Type                    | `simple`, `exec`, `idle`, `notify` (all run as `simple`), `forking`, `oneshot`
[Service]   | ExecStart               | a `-` prefix makes a failing `oneshot` command count as success; other prefixes are refused
[Service]   | User                    |
[Service]   | Group                   |
[Service]   | WorkingDirectory        |
[Service]   | Environment             | may be repeated; assignments with spaces in them need quotes
[Service]   | EnvironmentFile         | may be repeated; a leading `-` makes the file optional
[Service]   | ExecCondition           | may be repeated; exit status 1 to 254 skips the unit, 255 fails it
[Service]   | ExecStartPre            | may be repeated; a failure ends the start unless the command has `-`
[Service]   | ExecStartPost           | may be repeated; run once the unit is started
[Service]   | ExecReload              | may be repeated; used by `reload`; `$MAINPID` is the main process
[Service]   | ExecStop                | may be repeated; run before the unit's processes are signalled, with `$MAINPID`
[Service]   | ExecStopPost            | may be repeated; run after the unit stopped
[Service]   | PIDFile                 | for `Type=forking`
[Service]   | Restart                 | `always`; `on-failure` is treated as `always`
[Service]   | RemainAfterExit         |
[Service]   | StartLimitBurst         |
[Service]   | StartLimitInterval      | older name for `StartLimitIntervalSec`
[Service]   | KillSignal              | needs a `daemon` with `--signal` for full support
[Service]   | StandardOutput          | `journal` or `syslog`
[Service]   | StandardError           | `journal` or `syslog`
[Service]   | PrivateTmp              | partial; see above
[Service]   | UMask                   |
[Service]   | RootDirectory           | needs root
[Install]   | WantedBy                |

Other directives are read and ignored.

## Testing
`tests/systemd-compat/run` gives about 350 commands to shystemd and compares their exit codes and output
with the answers that systemd 255 gave, which are recorded in `tests/systemd-compat/answers`. The
differences that are intended are listed in `known-differences`; any other makes it fail. It installs
shystemd in a temporary directory and runs as an ordinary user. Set `DISABLE_JHOURNALD=` to run
it with `jhournald`, which it leaves out otherwise.

## Environment Variables

Shystemd uses GNU Make variables, which inherit from the environment, to represent variables in unit
files. These variables are preceded by their section labels and an underscore, so for example, the
PIDFile variable in the [Service] section becomes `$Service_PIDFile`. Shystemctl is careful to not
override any variables from the environment with defaults, so as long as those variables aren't
overridden by the unit definition (or template), they will have the same effect as though they were
actually part of the file. Similarly, variables which can be specified multiple times meaningfully
(eg. Environment) will be added to, with the first value coming from the environment. What this
means is that arbitrary extra settings can be injected from the environment without modifying the
unit files; this is expected to be useful for CI systems.

| Variable (install.sh)       | Details
|:----------------------------|---------------------------------------
| SHYSTEMD_PREFIX             | Where to install shystemd, default=`/` or `/usr/local` on Darwin

| Variable (general)          | Details
|:----------------------------|---------------------------------------
| make                        | Location of GNU Make 3.81 or higher
| SYSTEMD_CONF_ROOT           | Where systemd units are located, default=`${SHYSTEMD_PREFIX}/etc/system`
| SHYSTEMD_SCRATCH_DIR        | Location to write pid files, semaphores, etc
| SHYSTEMD_NO_PARALLELISM     | Disable starting/stopping units in parallel
| SHYSTEMD_PARALLELISM        | Limit # of units to start/stop in parallel, default=10
| SHYSTEMD_DEBUG              | Enable debug mode, eg show make rules as they are run
| SHYSTEMD_DRY_RUN            | Try (!!) not to do anything with side effects, print those commands instead
| SHYSTEMD_NO_SUDO            | Don't try to sudo when shystemd needs more permissions
| DISABLE_JHOURNALD           | Don't use jhournald, write stdout/stderr directly to logs w/o timestamps etc
| SHYSTEMD_ADM_GROUP          | The group which can read journals: `shystemd-journal`, `adm` or `systemd-journal`, whichever exists first; `admin` on macOS
| JHOURNALD_LOG_DIR           | Directory where logs and/or journals are stored
