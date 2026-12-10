NAME     := github-pr-richlinks
PREFIX   ?= $(HOME)/.local
BINDIR   := $(PREFIX)/bin
LABEL    := com.dansimau.$(NAME)
AGENT    := $(HOME)/Library/LaunchAgents/$(LABEL).plist
LOGDIR   := $(HOME)/Library/Logs/$(NAME)

.PHONY: build test release install uninstall start stop restart log clean

build:
	swift build

test:
	swift test


release:
	swift build -c release

install: release
	mkdir -p $(BINDIR) $(LOGDIR) $(dir $(AGENT))
	install -m 755 .build/release/$(NAME) $(BINDIR)/$(NAME)
	sed -e 's|@BIN@|$(BINDIR)/$(NAME)|g' -e 's|@LOGDIR@|$(LOGDIR)|g' -e 's|@LABEL@|$(LABEL)|g' \
	    launchagent.plist.template > $(AGENT)
	@echo "Installed $(BINDIR)/$(NAME) and $(AGENT). Run 'make start' to launch it."

uninstall: stop
	rm -f $(BINDIR)/$(NAME) $(AGENT)

# If the agent is already loaded, bootstrap fails with "Input/output error";
# restart it instead so a freshly installed binary is picked up.
start:
	@if launchctl print gui/$$(id -u)/$(LABEL) >/dev/null 2>&1; then \
	    echo "$(LABEL) is already loaded; restarting it"; \
	    launchctl kickstart -k gui/$$(id -u)/$(LABEL); \
	else \
	    launchctl bootstrap gui/$$(id -u) $(AGENT); \
	fi

# bootout returns before the agent is gone, and bootstrap fails until it is.
stop:
	-launchctl bootout gui/$$(id -u)/$(LABEL) 2>/dev/null
	@while launchctl print gui/$$(id -u)/$(LABEL) >/dev/null 2>&1; do sleep 0.2; done

restart: stop start

log:
	tail -f $(LOGDIR)/$(NAME).log

clean:
	rm -rf .build
