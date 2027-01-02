# @file		service.mk
#
#		Makefile for systemctl to handle actions for services.
#		Service definition files are filtered into .mk includes,
#		which this file then makes use of.
#
#               See parse_unit comment and systemd.init man page for unit
#		information re. unit_ nomenclature.
#
# @author	Wes Garland, wes@kingsds.network
# @date		Feb 2022
#

# Load config for this unit
systemDir ?= $(SHYSTEMD_SCRATCH_DIR)
scratchDir ?= $(SHYSTEMD_SCRATCH_DIR)
ifdef unit
  unit_prefix=$(shell echo "$(unit)" | sed 's/@.*//')
  unit_instance=$(shell echo "$(unit)" | sed -n 's/^[^@]*@//p')
  # name of the unit file, without .service: an instance without a file of its own uses the template's
  unit-source := $(if $(wildcard $(systemDir)/$(unit).service.mk),$(unit),$(if $(findstring @,$(unit)),$(unit_prefix)@,$(unit)))
  include $(systemDir)/$(unit-source).service.mk
  -include $(systemDir)/$(unit-source).service.deps
endif
include $(SHYSTEMD_ETC_DIR)/system-unit-defaults.mk

# Function to unescape specifies like %i in unit files, and arguments
# used with these from parse-unit
unescape = $(shell bash -c 'printf %b "$$1"' - '$(subst -,/,$(1))')

# What the unit's state files, logs and daemons are called: its name, with the characters which systemd
# allows in unit names but daemon does not in filenames encoded. See stateName() in for-each-unit.
state-name := $(subst \,.x5c.,$(subst :,.x3a.,$(subst @,.x40.,$(unit))))

# Basic parameters for running daemon
daemon=$(sudoRoot) $(userEnv) $(daemonCmd) -n $(state-name) -NU
pidfile = $(scratchDir)/$(state-name).pid
journal-pidfile = $(scratchDir)/journal-$(state-name).pid

daemonCmd=daemon -i
ifneq ($(Service_Type),forking)  # forking => daemon manages own pidfile
  daemon += -F $(pidfile)
endif
DAEMON_VER:=$(shell daemon --version | sed -e 's/daemon-//' -e 's/\./ /g')
DAEMON_MAJ_VER:=$(word 1,$(DAEMON_VER))
DAEMON_MIN_VER:=$(word 2,$(DAEMON_VER))
DAEMON_REV_VER:=$(word 3,$(DAEMON_VER))

# Permissions for running daemon. If we are not already running as the unit's
# correct user, the variables sudoRoot and sudoUser are defined, otherwise blank.
# sudoUser is the sudo command to become the unit's user. sudoRoot is the sudo
# command to become root, the command using sudoRoot must drop perms itself.
ifdef Service_User
  # Like systemd, a User= unit gets that user's HOME, USER and LOGNAME, not the caller's.
  # They are set in the environment daemon starts with, which the unit inherits.
  userEnv=env HOME=$(shell echo ~$(Service_User)) USER=$(Service_User) LOGNAME=$(Service_User)
  ifneq ($(Service_User),$(shell whoami)) 
    sudoUser=sudo -E --user=$(Service_User)
    sudoRoot=sudo -E
    daemon += -u$(Service_User):$(Service_Group)
  endif
  ifeq ($(Service_User),root)
    daemon += --idiot
  endif	
endif
ifdef ServiceGroup
  ifndef $(findstring $(ServiceGroup),$(shell groups))
    ifndef sudo
      sudoRoot=sudo -E
      daemon += -u$(Service_User):$(Service_Group)
    endif
    sudoUser += --group=$(Service_Group)
  endif
endif

ifdef SHYSTEMD_NO_SUDO
  ifdef sudoRoot
    $(warning Failed to $(MAKECMDGOALS) $(unit_fullname): Interactive authentication required.)
    $(error See system logs and '$(shystemctl_name) status $(unit_fullname)' for details.)
  endif
endif

# Neuter commands with side effects during --dry-run
ifdef SHYSTEMD_DRY_RUN
  daemon:=echo \> $(daemon)
  rm=@echo \> rm
  touch=@echo \> touch
  mkfifo=@echo \> mkfifo
else
  rm=rm
  touch=touch
  mkfifo=mkfifo
endif

# Basic Parameters to start / monitor services
launch = $(daemon) -D$(Service_WorkingDirectory)
ifdef Service_UMask
  launch += --umask=$(Service_UMask)
endif
ifdef Service_RootDirectory
  launch += --chroot=$(Service_RootDirectory)
endif
ifdef Service_Environment
  # the value as one shell argument, for the environment program to split
  environmentArg = '$(subst ','\'',$(Service_Environment))'
  start-deps += environment
  launch += $(shell "$(SHYSTEMD_LIB_DIR)"/environment $(environmentArg) 2>/dev/null)
endif
ifdef Service_EnvironmentFile
  start-deps += environment-files
  launch += $(shell "$(SHYSTEMD_LIB_DIR)"/environment-file $(Service_EnvironmentFile) 2>/dev/null)
endif
ifeq ($(Service_Restart),always)
  launch += --respawn
  ifdef Service_StartLimitInterval
    Unit_StartLimitIntervalSec=$(Service_StartLimitInterval)
  endif
  ifdef Unit_StartLimitIntervalSec
    launch += --delay=$(Unit_StartLimitIntervalSec)
  else
    launch += --delay=10
  endif
endif
ifeq ($(Service_Restart),on-failure)
  # no support for on-failure, treat like always
  launch += --respawn
endif
ifeq ($(Service_Type),oneshot)
  launch += --foreground
endif
ifdef Service_StartLimitBurst
  launch += --limit=$(Service_StartLimitBurst)
endif

# Logging
ifeq ($(Service_StandardOutput),syslog)
  launch += --stdout=local7.debug -l local7.info
else ifeq ($(Service_StandardOutput),journal)
  launch += --stdout=$(JHOURNALD_LOG_DIR)/$(state-name).$(journal_ext) -l $(JHOURNALD_LOG_DIR)/$(state-name).$(journal_ext)
  start-deps += $(JHOURNALD_LOG_DIR)/$(state-name).$(journal_ext) start-journal
endif
ifeq ($(Service_StandardError),syslog)
  launch += --stdout=local7.notice -b local7.error
else ifeq ($(Service_StandardError),journal)
  launch += --stderr=$(JHOURNALD_LOG_DIR)/$(state-name).$(journal_ext) -b $(JHOURNALD_LOG_DIR)/$(state-name).$(journal_ext)
endif
ifdef DISABLE_JHOURNALD
  journal_ext=log
else
  journal_ext=pipe
endif

# Try to emulate PrivateTmp with extra deps and TMPDIR - not very complete (yet?)
# Future: investigate FireJail for PrivateTmp, PrivateBin, etc
ifdef Service_PrivateTmp
  start-deps += mk-private-tmp
  stop-deps += rm-private-tmp
  launch += -e "TMPDIR=$(shell head -1 $(scratchDir)/$(state-name).privateRoot)"
endif

###############################################################################
# Unit state, as systemd's ACTIVE and SUB: active running, activating auto-restart (daemon is
# waiting to respawn the unit), active exited (RemainAfterExit=yes after the unit ran) or
# inactive dead. ps works on any user's process, so no sudo is needed.
ifeq ($(Service_Type),forking)
  main-pid = $(shell head -1 $(Service_PIDFile) 2>/dev/null)
else
  main-pid = $(shell [ -f $(pidfile) ] && pgrep -P `head -1 $(pidfile)` 2>/dev/null | head -1)
endif
active-state = $(shell \
  if [ -f $(pidfile) ] && ps -p `head -1 $(pidfile)` >/dev/null 2>&1; then \
    if [ "$(Service_Type)" = forking ] || pgrep -P `head -1 $(pidfile)` >/dev/null; then echo active running; \
    else echo activating auto-restart; fi; \
  elif [ -f $(scratchDir)/$(state-name).ran ]; then echo active exited; \
  elif [ "$(failed)" ]; then echo failed failed; \
  else echo inactive dead; fi)

# A unit failed when its command did, unless the command has the - prefix. The exit status is in
# exit-status-file, which says "log" when it is to be had from daemon's last message about the process in
# the unit's log. As under systemd, a process which SIGHUP, SIGINT,
# SIGPIPE or SIGTERM ended did not fail.
failed = $(if $(findstring -,$(Service_ExecStart_prefix)),,$(filter-out 0,$(shell \
  status=`cat $(exit-status-file) 2>/dev/null`; \
  if [ "$$status" != log ]; then echo $$status; \
  else tail -n 50 $(unit-log) 2>/dev/null \
    | sed -n -e 's/.*client (pid [0-9]*) exited with \([0-9]*\) status, .*/\1/p' \
             -e 's/.*client (pid [0-9]*) killed by signal \([0-9]*\), .*/signal-\1/p' \
    | tail -n 1 | sed -E 's/^signal-(1|2|13|15)$$/0/'; fi)))
unit-log = $(if $(filter journal,$(Service_StandardOutput)),$(if $(filter oneshot forking,$(Service_Type)),/dev/null,$(JHOURNALD_LOG_DIR)/$(state-name).$(if $(filter log,$(journal_ext)),log,journal)),/dev/null)

# A masked unit's file is a link to /dev/null (shystemctl mask)
unit-file = $(SYSTEMD_CONF_ROOT)/system/$(unit-source).service
masked = $(shell [ "`readlink '$(unit-file)'`" = /dev/null ] && echo masked)
load-state = $(if $(masked),masked,loaded)

# A unit with an [Install] section is enabled when a target's .wants directory has a link to it; a
# template is indirect when one of its instances is
wants = $(wildcard $(SYSTEMD_CONF_ROOT)/system/*.wants/$(1).service)
enabled-state = $(if $(masked),masked,$(if $(Install_WantedBy),$(or \
  $(if $(call wants,$(unit)),enabled),$(if $(filter %@,$(unit)),$(if $(call wants,$(unit)*),indirect)),disabled),static))

# Display unit status
status:
	@printf "%s\t%s\t%s\t%s\t%s\n" "$(unit)" $(load-state) $(active-state) "$(Unit_Description)"

show-active-state:
	@echo $(active-state)

show-enabled-state:
	@echo $(enabled-state)

show-status:
ifneq ($(masked),)
	@echo "* $(unit).service"
	@echo "     Loaded: masked (Reason: Unit $(unit).service is masked.)"
else
	@echo "* $(unit).service - $(Unit_Description)"
	@echo "     Loaded: loaded ($(unit-file); $(enabled-state))"
endif
	@echo "     Active: $(word 1,$(active-state)) ($(word 2,$(active-state)))"
	@[ ! "$(main-pid)" ] || echo "   Main PID: $(main-pid)"

###############################################################################
# Send a signal (SHYSTEMD_KILL_SIGNAL, default TERM) to the unit's processes
kill: signal = $(if $(SHYSTEMD_KILL_SIGNAL),$(SHYSTEMD_KILL_SIGNAL),TERM)
kill:
ifeq ($(Service_Type),forking)
	@[ -f $(Service_PIDFile) ] && $(sudoUser) pkill -$(signal) -F $(Service_PIDFile) \
	  || { echo "Failed to kill unit $(unit).service: no process" >&2; exit 1; }
else
	@[ -f $(pidfile) ] && $(sudoUser) pkill -$(signal) -P `head -1 $(pidfile)` \
	  || { echo "Failed to kill unit $(unit).service: no process" >&2; exit 1; }
endif

###############################################################################
# Forget that the unit failed
reset-failed:
	@[ ! "$(failed)" ] || { rm -f $(exit-status-file); echo 0 > $(exit-status-file); }

###############################################################################
# Unit properties, as systemctl show prints them. $(info) prints values without a shell, so
# quotes in them need no escaping.
show-properties:
	$(info Id=$(unit).service)
	$(info Description=$(Unit_Description))
	$(info LoadState=$(load-state))
	$(info ActiveState=$(word 1,$(active-state)))
	$(info SubState=$(word 2,$(active-state)))
	$(info UnitFileState=$(enabled-state))
	$(info FragmentPath=$(unit-file))
	$(info MainPID=$(if $(main-pid),$(main-pid),0))
	$(info Type=$(Service_Type))
	$(info User=$(Service_User))
	$(info Group=$(Service_Group))
	$(info WorkingDirectory=$(Service_WorkingDirectory))
	$(info Environment=$(Service_Environment))
	$(info EnvironmentFiles=$(Service_EnvironmentFile))
	$(info ExecStart=$(Service_ExecStart))
	$(info ExecCondition=$(call exec-commands,ExecCondition))
	$(info ExecStartPre=$(call exec-commands,ExecStartPre))
	$(info ExecStartPost=$(call exec-commands,ExecStartPost))
	$(info ExecReload=$(call exec-commands,ExecReload))
	$(info ExecStop=$(call exec-commands,ExecStop))
	$(info ExecStopPost=$(call exec-commands,ExecStopPost))
	$(info Restart=$(if $(Service_Restart),$(Service_Restart),no))
	$(info RemainAfterExit=$(if $(filter yes,$(Service_RemainAfterExit)),yes,no))
	$(info PIDFile=$(Service_PIDFile))
	$(info KillSignal=$(Service_KillSignal))
	$(info After=$(Unit_After))
	$(info Wants=$(Unit_Wants))
	$(info Requires=$(Unit_Requires))
	$(info WantedBy=$(Install_WantedBy))
	@:

###############################################################################
# Reload a unit with its ExecReload=, which can use $MAINPID as under systemd
reload:
ifeq ($(strip $(Service_ExecReload_list)),)
	@echo "Failed to reload $(unit).service: Job type reload is not applicable for unit $(unit).service." >&2; exit 2
else
	@[ "$(word 1,$(active-state))" = active ] \
	  || { echo "Failed to reload $(unit).service: $(unit).service is not active." >&2; exit 1; }
	$(exportEnvironment) $(exec-output) export MAINPID=$(main-pid); $(call exec-list,ExecReload) true
endif

###############################################################################
# Figure out if a unit is running
running:
	$(daemon) --running && echo RUNNING

###############################################################################
# Generate unit dependencies - used by daemon-reload - similar to makedepend
.PHONY: deps
deps: $(JHOURNALD_LOG_DIR)/$(state-name).journal
ifdef SHYSTEMD_DEBUG
	@echo Building deps - $(unit) is needed by $(Install_WantedBy)
endif
	$(shell $(foreach dep, $(Install_WantedBy), echo start: start-$(unit_prefix) >> $(systemDir)/$(dep).deps;))
	$(shell $(foreach dep, $(Install_WantedBy), echo stop:  stop-$(unit_prefix)  >> $(systemDir)/$(dep).deps;))
	$(shell $(foreach dep, $(Unit_After), echo start: start-$(dep) >> $(systemDir)/$(unit_prefix).deps;))
	$(shell $(foreach dep, $(Unit_After), echo stop:  stop-$(dep)  >> $(systemDir)/$(unit_prefix).deps;))
	@true

###############################################################################
# Troubleshooting targets
show-config:
	@echo pwd=$(shell pwd)	
	@echo launch="$(launch)"
	@echo "Service_User=$(Service_User)"
	@echo "sudoUser=$(sudoUser)"

# Make this target a dependency to dump info before other target
debug:
	@echo "unit=$(unit)"
	@echo "pidfile=$(pidfile)"
	@echo "systemDir=$(systemDir)"
	@echo "whoami=$(shell whoami)"
	@cat $(systemDir)/$(unit-source).service.mk
	@echo start deps: $(start-deps)
	@echo Unit_ConditionPathExists=$(Unit_ConditionPathExists)

show-unit-config: debug show-config

###############################################################################
# ConditionPathExists: a unit whose condition is not met is skipped, and start succeeds. A path which
# starts with ! must not exist.
condition-path-exists = $(foreach path,$(Unit_ConditionPathExists),$(if $(filter !%,$(path)),\
  [ ! -e '$(patsubst !%,%,$(path))' ],[ -e '$(path)' ]) \
  || { echo "$(unit).service was skipped because of an unmet condition check (ConditionPathExists=$(path))." >&2; exit 0; };)

###############################################################################
# Block starting if Service_Environment can't be split into assignments
.PHONY: environment
environment:
	@"$(SHYSTEMD_LIB_DIR)"/environment $(environmentArg) > /dev/null

###############################################################################
# Block starting if a required file in Service_EnvironmentFile is missing
environment-files:
	@"$(SHYSTEMD_LIB_DIR)"/environment-file $(Service_EnvironmentFile) > /dev/null

###############################################################################
# Start a unit
#
# Launches an instance of daemon to monitor the process, and (by means of $(start-deps)),
# and instance which monitors jhournald if this service is configured ot used the journal.
#
# ExecStart's $VAR and ${VAR} are expanded by the shell running this rule, with the unit's
# Environment= and EnvironmentFile= exported first so that they take the unit's values, as
# systemd does.
exportEnvironment = $(if $(Service_Environment),$(shell "$(SHYSTEMD_LIB_DIR)"/environment --export $(environmentArg) 2>/dev/null))
ifdef Service_EnvironmentFile
  exportEnvironment += $(shell "$(SHYSTEMD_LIB_DIR)"/environment-file --export $(Service_EnvironmentFile) 2>/dev/null)
endif

# daemon ignores SIGHUP while it detaches, and units would inherit that; under systemd they start
# with SIGHUP at its default, which shell scripts need in order to trap it. GNU env can restore it.
defaultSignals := $(shell env --default-signal=HUP true 2>/dev/null && echo env --default-signal=HUP)

# Commands given by a numbered directive (see parse-unit), as shell commands run as the unit's
# user, one after another. $(call exec-list,ExecStartPre) stops at a failing command (unless it
# has the - prefix); $(call exec-list-all,ExecStop) reports it and goes on.
exec-list = $(foreach n,$(Service_$(1)_list),$(sudoUser) $(Service_$(1)_$(n)) >&3 2>&3 \
  $(if $(findstring -,$(Service_$(1)_$(n)_prefix)),|| true,|| { echo "$(unit).service: $(1) failed" >&2; exit 1; });)
exec-list-all = $(foreach n,$(Service_$(1)_list),$(sudoUser) $(Service_$(1)_$(n)) >&3 2>&3 \
  || echo "$(unit).service: $(1) failed" >&2;)
# The commands of a numbered directive, for show
exec-commands = $(foreach n,$(Service_$(1)_list),{ $(Service_$(1)_$(n)_prefix)$(Service_$(1)_$(n)) })

# File descriptor 3 for the Exec* commands' output: the unit's journal or log when it is open
# (a pipe with no reader would block), otherwise the caller's output
exec-output = if [ "$(Service_StandardOutput)" = journal ] \
  && { [ "$(journal_ext)" = log ] || pkill -0 -F $(journal-pidfile) 2>/dev/null; }; \
  then exec 3>>$(JHOURNALD_LOG_DIR)/$(state-name).$(journal_ext); else exec 3>&1; fi;

# ExecCondition: exit status 1 to 254 skips the unit (start succeeds), 255 or a signal fails it
exec-condition = $(foreach n,$(Service_ExecCondition_list),$(sudoUser) $(Service_ExecCondition_$(n)) >&3 2>&3; \
  rc=$$?; [ $$rc = 0 ] || { [ $$rc -lt 255 ] \
  && { echo "$(unit).service: condition not met, not starting" >&2; exit 0; }; \
  echo "$(unit).service: ExecCondition failed" >&2; exit 1; };)

# Of the Exec*= command prefixes, shystemd supports - (a failing command counts as success)
all-prefixes = $(Service_ExecStart_prefix) $(foreach v,ExecCondition ExecStartPre ExecStartPost ExecReload ExecStop ExecStopPost,$(foreach n,$(Service_$(v)_list),$(Service_$(v)_$(n)_prefix)))
unsupported-prefixes = $(strip $(foreach c,@ : + ! |,$(findstring $(c),$(all-prefixes))))
ifneq ($(unsupported-prefixes),)
  start-deps := refuse-prefixes
endif
refuse-prefixes:
	@echo "Failed to start $(unit).service: shystemd does not support the command prefix '$(unsupported-prefixes)'." >&2; exit 1

# daemon exits 0 whatever its client does, so a oneshot command runs under a shell that records
# its exit status, and start fails on a non-zero one unless the command has the - prefix
exit-status-file = $(scratchDir)/$(state-name).status
ifeq ($(Service_Type),oneshot)
  record-exit-status = /bin/sh -c '"$$@"; echo $$? > $(exit-status-file)' sh
endif

# A masked unit cannot be started, not even as another unit's dependency
ifneq ($(masked),)
  start-deps := refuse-masked
endif
refuse-masked:
	@echo "Failed to start $(unit).service: Unit $(unit).service is masked." >&2; exit 1

ifeq ($(Service_Type),oneshot)
ifeq ($(findstring -,$(Service_ExecStart_prefix)),)
  check-exit-status = status=`cat $(exit-status-file) 2>/dev/null`; [ "$${status:-0}" = 0 ] \
    || { echo "Job for $(unit).service failed because the control process exited with error code $$status." >&2; exit 1; };
endif
endif

# daemon returns before it has written its pidfile and run the unit's command. Wait for the command's
# process, so that the unit is active when start returns, or for the log to say that it has come and gone.
# The 5 second limit is for a command which was gone at once and has no log to say so.
ifeq ($(filter oneshot forking,$(Service_Type)),)
  log-start = logStart=`cat $(unit-log) 2>/dev/null | wc -c`;
  wait-for-process = tries=0; while [ $$tries -lt 100 ]; do \
    daemonPid=`head -1 $(pidfile) 2>/dev/null`; \
    if [ "$$daemonPid" ] && pgrep -P "$$daemonPid" >/dev/null; then break; fi; \
    if tail -c +$$((logStart + 1)) $(unit-log) 2>/dev/null \
      | grep -qE 'client \(pid [0-9]*\) (exited|killed)'; then break; fi; \
    tries=$$((tries + 1)); sleep 0.05; done;
endif

# One shell runs the whole start, so that a failing ExecStartPre or an unmet ExecCondition can end it.
# As under systemd, the unit's stdin is /dev/null. When it is a socket, daemon takes its parent for inetd
# and does not go into the background.
start: $(start-deps)
	@[ ! "$(SHYSTEMD_VERBOSE)" ] || echo Starting unit $(unit)
	@rm -f $(exit-status-file); echo 0 > $(exit-status-file)
	$(condition-path-exists) \
	$(exportEnvironment) \
	$(exec-output) \
	$(exec-condition) \
	$(call exec-list,ExecStartPre) \
	$(if $(record-exit-status),rm -f,echo log >) $(exit-status-file); \
	$(log-start) \
	< /dev/null $(launch) -- $(record-exit-status) $(defaultSignals) $(Service_ExecStart) || exit 1; \
	$(check-exit-status) \
	$(wait-for-process) \
	$(call exec-list,ExecStartPost) \
	$(if $(filter yes,$(Service_RemainAfterExit)),$(touch) $(scratchDir)/$(state-name).ran;) \
	true

stop: daemon-pid=$(shell head -1 $(pidfile) 2>/dev/null)
###############################################################################
# Stop a unit
#
# - Type=Forking services should have PIDFile set, so that we kill the service daemon, 
#   rather than the pid that $(daemon) was launched as
stop: daemon-pid=$(shell head -1 $(pidfile) 2>/dev/null)
stop: $(stop-deps)
	@[ ! "$(SHYSTEMD_VERBOSE)" ] || echo Stopping unit $(unit)
	$(rm) -f $(scratchDir)/$(state-name).ran
	$(if $(Service_ExecStop_list),$(exportEnvironment) $(exec-output) export MAINPID=$(main-pid); $(call exec-list-all,ExecStop) true)
ifeq ($(Service_Type),forking) 
        # service-managed pid file, daemon has already exited
	[ -f $(Service_PIDFile) ] && $(sudoUser) pkill -$(Service_KillSignal) -F $(Service_PIDFile) || true
	[ -f $(Service_PIDFile) ] && $(sudoUser) pkill -0 -F $(Service_PIDFile) && sleep 1 && $(sudoUser) pkill -TERM -F $(Service_PIDFile) || true
	[ -f $(Service_PIDFile) ] && $(sudoUser) pkill -0 -F $(Service_PIDFile) && sleep 1 && $(sudoUser) pkill -TERM -F $(Service_PIDFile) || true
	[ -f $(Service_PIDFile) ] && $(sudoUser) pkill -0 -F $(Service_PIDFile) && sleep 1 && $(sudoUser) pkill -9    -F $(Service_PIDFile) || true
	rm -f $(Service_PIDFile)
else
	[ -f $(pidfile) -a "$(daemon-pid)" ] && $(sudoUser) pkill -$(Service_KillSignal) -P $(daemon-pid) . || true
	[ -f $(pidfile) ] && $(daemon) --stop && sleep 0.1 || true
	[ -f $(pidfile) -a "$(daemon-pid)" ] && $(sudoUser) pkill -0 -P $(daemon-pid) . && sleep 1 && $(sudoUser) pkill -TERM -P $(daemon-pid) . || true
	[ -f $(pidfile) -a "$(daemon-pid)" ] && $(sudoUser) pkill -0 -P $(daemon-pid) . && sleep 1 && $(sudoUser) pkill -TERM -P $(daemon-pid) . || true
	[ -f $(pidfile) -a "$(daemon-pid)" ] && $(sudoUser) pkill -0 -P $(daemon-pid) . && sleep 1 && $(sudoUser) pkill -TERM -P $(daemon-pid) . || true
	[ -f $(pidfile) -a "$(daemon-pid)" ] && $(sudoUser) pkill -0 -P $(daemon-pid) . && sleep 1 && $(sudoUser) pkill -9    -P $(daemon-pid) . || true
	[ -f $(pidfile) ] && $(sudoUser) pkill -9 -F $(pidfile) || true
endif 
	$(if $(Service_ExecStopPost_list),$(exportEnvironment) $(exec-output) $(call exec-list-all,ExecStopPost) true)
        # Tell jhournald to stop, then make it stop.
	[ -f $(journal-pidfile) ] && $(sudoRoot) daemon -n jhournald-$(state-name) -NUF $(journal-pidfile) --stop && sleep 0.1 || true
	[ -f $(journal-pidfile) ] && sleep 1 && $(sudoUser) pkill -TERM -F $(journal-pidfile) 2>/dev/null	|| true
	[ -f $(journal-pidfile) ] && sleep 1 && $(sudoUser) pkill -TERM -F $(journal-pidfile) 2>/dev/null	|| true
	[ -f $(journal-pidfile) ] && sleep 1 && $(sudoUser) pkill -TERM -F $(journal-pidfile) 2>/dev/null	|| true
	[ -f $(journal-pidfile) ] && sleep 1 && $(sudoUser) pkill -9    -F $(journal-pidfile)			|| true
        # remove the journald pidfile only if the process is not running
	[ ! -f $(journal-pidfile) ] || ! $(sudoUser) pkill -0 -F $(journal-pidfile)
	rm -f $(journal-pidfile)

###############################################################################
# Restart a unit
restart: $(start-deps)
	[ -f $(pidfile) ] && $(daemon) --restart || $(MAKE) unit="$(unit)" -f "${SHYSTEMD_LIB_DIR}"/service.mk stop
	$(MAKE) unit="$(unit)" -f "${SHYSTEMD_LIB_DIR}"/service.mk start

###############################################################################
# Pattern rules start and stop dependencies via submake. Dependencies are listed
# in *.deps files, their target names begin with start- and stop-, and are built
# by daemon-reload.
stop-%:
	$(MAKE) unit="$*" -f "${SHYSTEMD_LIB_DIR}"/service.mk stop
start-%:
	$(MAKE) unit="$*" -f "${SHYSTEMD_LIB_DIR}"/service.mk start

###############################################################################
# Set up resources that daemon will need to talk to jhournald or log files
$(JHOURNALD_LOG_DIR):
	"${SHYSTEMD_LIB_DIR}"/make-journal-dir "$@" "${SHYSTEMD_ADM_GROUP}"
$(JHOURNALD_LOG_DIR)/$(state-name).journal: $(JHOURNALD_LOG_DIR)
	$(sudoUser) sh -c 'umask 027; : >> "$@"'

ifndef DISABLE_JHOURNALD
$(JHOURNALD_LOG_DIR)/$(state-name).pipe: $(JHOURNALD_LOG_DIR)
	test -p $@ || $(sudoUser) $(mkfifo) $@
ifeq ($(Service_Restart),always)
start-journal: daemon-opts+=--respawn
endif

###############################################################################
# Start the journal if it is not running - jhournald reads the output pipe, adds
# a synthetic timestamp and pid, and writes to the .journal file.
start-journal: $(JHOURNALD_LOG_DIR)/$(state-name).$(journal_ext)
	$(sudoUser) $(daemonCmd) -n jhournald-$(state-name) -NUF $(journal-pidfile) --running || \
	< /dev/null $(sudoUser) $(daemonCmd) -n jhournald-$(state-name) -NUF $(journal-pidfile) $(daemon-opts) \
	  --stdout=$(JHOURNALD_LOG_DIR)/jhournald-$(unit).stdout \
	  --stderr=$(JHOURNALD_LOG_DIR)/jhournald-$(unit).stderr \
	  -- ${SHYSTEMD_BIN_DIR}/jhournald --daemon-pidfile=$(pidfile) $(addprefix --name=,$(notdir $(first-word Service_ExecStart))) $(state-name)
else
###############################################################################
# Make sure we can make a log since the journals are turned off
start-journal: $(JHOURNALD_LOG_DIR)/$(state-name).log $(JHOURNALD_LOG_DIR)
	@true
$(JHOURNALD_LOG_DIR)/$(state-name).log: $(JHOURNALD_LOG_DIR)
	@$(sudoUser) sh -c 'date >> "$@"'
endif # DISABLE_JHOURNALD

###############################################################################
# Beware - private root support is incomplete and untested
# Alternate pointer implementation idea: use a symlink and dereference with realpath
ifndef SHYSTEMD_DRY_RUN
privateRootPtr=$(scratchDir)/$(state-name).privateRoot
mk-private-root:
	$(sudoRoot) mktemp -d $(SHYSTEMD_PRIVATE_TMP_ROOT).$(unit).XXXXXX > $(privateRootPtr)
	$(sudoRoot) chown $(Service_User):$(Service_Group) $(shell head -1 $(privateRootPtr))
mk-private-tmp: privateRoot=$(shell head -1 $(privateRootPtr))
mk-private-tmp: mk-private-root
	$(sudoRoot) mkdir -m1777 $(shell head -1 $(privateRootPtr))/tmp
	$(sudoRoot) chown $(Service_User):$(Service_Group) $(shell head -1 $(privateRootPtr))/tmp
rm-private-tmp: privateRoot=$(shell head -1 $(privateRootPtr))
rm-private-tmp:
	@!test -z $(strip $(privateRoot))
	@test $(privateRoot) != /
	$(sudoUser) rm -rf $(privateRoot)/tmp
rm-private-root: privateRoot=$(shell head -1 $(privateRootPtr))
rm-private-root: rm-private-tmp
	$(sudoRoot) rmdir $(privateRoot)
	$(sudoRoot) rm $(privateRootPtr)
endif #SHYSTEMD_DRY_RUN
