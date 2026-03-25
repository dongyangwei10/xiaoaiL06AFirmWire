.DEFAULT_GOAL := help

OCI_REPO = ghcr.io/duhow/xiaoai-patch
OCI_DIR = docker_pull

BUILD_DIR = squashfs-root
DATETIME := $(shell date +%y%m%d-%H%M)
DATE := $(shell date +%y%m%d)
MODEL ?= none
override MODEL := $(shell echo $(MODEL) | tr '[:upper:]' '[:lower:]')
FILE ?= mico_$(MODEL)/root.squashfs
LINUX ?= mico_$(MODEL)/boot.img
IMAGE_NAME = image-$(DATETIME)
DESTDIR ?= release/$(MODEL)
RELEASE_DIR = $(DESTDIR)/release_$(DATETIME)
RELEASE_FILE = $(DESTDIR)/mico_firmware.tar
BLOCKSIZE = 131072
COMPRESSION = xz

ifeq ($(MODEL), lx06)
IMAGE_MAX_SIZE := 41943040
endif

.PHONY: all clean clean-packages pull extract patch build release help

all: extract patch build release

extract: extract_squashfs
build: prebuild build_squashfs postbuild

extract_squashfs:
	unsquashfs -d $(BUILD_DIR) $(FILE)

prebuild:
ifeq ($(MODEL),none)
	$(error Please specify MODEL)
endif
	rm -f $(BUILD_DIR)/patched 2>/dev/null
	mkdir -p $(DESTDIR)

postbuild:
	rm -f $(DESTDIR)/latest 2>/dev/null
	ln -sf $(IMAGE_NAME) $(DESTDIR)/latest

get_version:
MICO_VERSION = $(BUILD_DIR)/usr/share/mico/version
ROOTFS_VERSION = $(shell grep 'option ROOTFS' $(MICO_VERSION) | awk '{print $$3}' | tr -d "'")
ROM_VERSION = $(shell grep 'option ROM' $(MICO_VERSION) | awk '{print $$3}' | tr -d "'")

release_set_config:
	mkdir -p $(RELEASE_DIR)
	@cp -vf $(MICO_VERSION) $(RELEASE_DIR)/metadata
	@IMAGE_MD5=$(shell md5sum $(DESTDIR)/$(IMAGE_NAME) | cut -d ' ' -f 1); \
	echo "" >> $(RELEASE_DIR)/metadata; \
	echo "config core 'hash'" >> $(RELEASE_DIR)/metadata; \
	printf "\toption ROOTFS '%s'\n" "$$IMAGE_MD5" >> $(RELEASE_DIR)/metadata
ifneq ($(LINUX),none)
	@LINUX_MD5=$(shell md5sum $(LINUX) | cut -d ' ' -f 1); \
	printf "\toption LINUX '%s'\n" "$$LINUX_MD5" >> $(RELEASE_DIR)/metadata
endif

release_pack:
	@cp -v $(DESTDIR)/$(IMAGE_NAME) $(RELEASE_DIR)/root.squashfs
	@cp -v $(BUILD_DIR)/bin/update.sh $(RELEASE_DIR)/
ifneq ($(LINUX),none)
	@cp -v $(LINUX) $(RELEASE_DIR)/boot.img
endif
	tar -cf $(RELEASE_FILE) -C $(RELEASE_DIR) .

release: get_version release_set_config release_pack
	@MD5TAR=$(shell md5sum $(RELEASE_FILE) | cut -d ' ' -f 1); \
	MD5TAR_SHORT=$$(echo $$MD5TAR | rev | cut -c 1-7 | rev); \
	mv $(RELEASE_FILE) $(DESTDIR)/mico_firmware_$${MD5TAR_SHORT}_$(DATE)_$(MODEL).tar ; \
	echo "> Release created: mico_firmware_$${MD5TAR_SHORT}_$(DATE)_$(MODEL).tar - $$MD5TAR"
	@rm -rf $(RELEASE_DIR)

build_squashfs:
	mksquashfs $(BUILD_DIR) $(DESTDIR)/$(IMAGE_NAME) -comp $(COMPRESSION) -noappend -all-root -always-use-fragments -b $(BLOCKSIZE)
	@[ -n "$(IMAGE_MAX_SIZE)" ] && \
	[ "`stat -L -c %s $(DESTDIR)/$(IMAGE_NAME)`" -ge "$(IMAGE_MAX_SIZE)" ] && \
	  echo "!!! WARNING: Image built is larger than allowed! - $(IMAGE_MAX_SIZE)" && exit 1 \
	|| true

patch:
ifeq ($(MODEL),none)
	$(error Please specify MODEL)
endif
	@for PATCH in scripts/??_*.sh; do \
		echo ">> $$PATCH"; \
		ROOTFS=$(BUILD_DIR) MODEL=$(MODEL) sh $$PATCH 2>&1; \
		EXITCODE=$$? ; \
		if [ $$EXITCODE -ne 0 ]; then \
			echo "!!! ERROR: $$PATCH failed with exit code $$EXITCODE"; \
			kill $$PPID ; \
		fi; \
		echo "----"; \
	done | tee -a patch.log
	@touch $(BUILD_DIR)/patched

clean:
	rm -rf $(BUILD_DIR) 2>/dev/null

clean-packages:
	rm -rf build-packages/s2t
	rm -rf build-packages/staging
	rm -rf build-packages/build

pull:
ifeq ($(MODEL),none)
	$(error Please specify MODEL)
endif
	@if [ -n "$(wildcard $(BUILD_DIR)/*)" ]; then echo "$(BUILD_DIR) is not empty, clean before pulling"; exit 1; fi
	@mkdir -p $(OCI_DIR) $(BUILD_DIR)
	docker inspect $(OCI_REPO)/$(MODEL):base >/dev/null || docker pull $(OCI_REPO)/$(MODEL):base
	docker image save $(OCI_REPO)/$(MODEL):base | tar x -C $(OCI_DIR)
	@IMAGE=`jq -r '.[0].Layers[0]' $(OCI_DIR)/manifest.json`; \
	  tar xf $(OCI_DIR)/$$IMAGE -C $(BUILD_DIR)
	@rm -rf $(OCI_DIR)

$(BUILD_DIR): extract
$(BUILD_DIR)/patched: patch

help:
	@echo "Usage (as root): "
	@echo ""
	@echo "  make extract FILE=mtd4   - Extract the content of the image."
	@echo "                             Beware $(BUILD_DIR) will be deleted!"
	@echo ""
	@echo "  make patch MODEL=lx06    - Apply patches."
	@echo ""
	@echo "  make build MODEL=lx06    - Create a new image in release folder."
	@echo ""
	@echo "  make release MODEL=lx06  - Creates a packed release image in release folder."
	@echo ""
