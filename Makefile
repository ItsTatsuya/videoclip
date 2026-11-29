PROJECT     := videoclip
PACKAGE     := videoclip
# PREFIX is a path to the mpv config directory,
# e.g. ~/.config/mpv/ or $pkgdir/etc/mpv when using PKGBUILD.
PREFIX      ?= $(HOME)/.config/mpv
BRANCH      ?= master
VERSION     ?= $(shell git describe --tags $(BRANCH) 2>/dev/null || echo dev)
RELEASE_DIR := .github/RELEASE
ZIP         := $(RELEASE_DIR)/$(PROJECT)_$(VERSION).zip

# Installer layout (root main.lua shim, LICENSE, videoclip/) for docs/install.ps1 and docs/install.sh.
INSTALLER_ZIP       := $(RELEASE_DIR)/$(PROJECT)-installer.zip
INSTALLER_TAR       := $(RELEASE_DIR)/$(PROJECT)-installer.tar.gz
CHECKSUMS           := $(RELEASE_DIR)/SHA256SUMS

EXAMPLE_CONFIG      := $(PROJECT)/config/default_config.conf
EXAMPLE_CONFIG_COPY := $(RELEASE_DIR)/$(PACKAGE).conf

.PHONY: all install uninstall clean FORCE

all: $(ZIP) $(EXAMPLE_CONFIG_COPY) $(CHECKSUMS)

$(RELEASE_DIR):
	mkdir -p "$@"

# Archives are built from git, not from files make can track, so they are always rebuilt.
FORCE:

$(ZIP): FORCE | $(RELEASE_DIR)
	git archive \
	--prefix=$(PROJECT)/ \
	--format=zip \
	--output "$@" \
	"$(BRANCH):$(PROJECT)"

$(INSTALLER_ZIP) $(INSTALLER_TAR): FORCE | $(RELEASE_DIR)
	git archive --prefix=$(PROJECT)/ --output "$@" "$(BRANCH)" main.lua LICENSE $(PROJECT)

$(CHECKSUMS): $(INSTALLER_ZIP) $(INSTALLER_TAR)
	cd "$(RELEASE_DIR)" && sha256sum $(notdir $^) > $(notdir $@)

$(EXAMPLE_CONFIG_COPY): $(EXAMPLE_CONFIG) | $(RELEASE_DIR)
	cp -- "$<" "$@"

install: $(EXAMPLE_CONFIG)
	@echo "Installing $(PROJECT) to $(PREFIX)/scripts/$(PROJECT)/"
	install -d "$(PREFIX)/scripts/$(PROJECT)/"
	cp -a -- "./$(PROJECT)" "$(PREFIX)/scripts/"
	if [ ! -f "$(PREFIX)/script-opts/$(PACKAGE).conf" ]; then \
		install -d "$(PREFIX)/script-opts" && \
		install -m 644 "$(EXAMPLE_CONFIG)" "$(PREFIX)/script-opts/$(PACKAGE).conf"; \
	fi

uninstall:
	rm -rf -- "$(PREFIX)/scripts/$(PROJECT)"

clean:
	rm -vf -- "$(EXAMPLE_CONFIG_COPY)" "$(RELEASE_DIR)/$(PROJECT)_"*.zip \
		"$(INSTALLER_ZIP)" "$(INSTALLER_TAR)" "$(CHECKSUMS)"
