PACKAGES := $(patsubst %/debian/control,%,$(wildcard */debian/control))
DPKG_BUILDPACKAGE_FLAGS ?=

.PHONY: all clean test test-unit test-static

all:
	@set -e; for pkg in $(PACKAGES); do \
		echo "== building $$pkg"; \
		(cd "$$pkg" && dpkg-buildpackage -b -us -uc $(DPKG_BUILDPACKAGE_FLAGS)); \
	done

clean:
	rm -f *.udeb *.changes *.buildinfo
	@set -e; for pkg in $(PACKAGES); do \
		rm -rf "$$pkg/debian/.debhelper" "$$pkg/debian/tmp" "$$pkg/debian/$$pkg"; \
		rm -f "$$pkg/debian/debhelper-build-stamp" "$$pkg/debian/files" \
			"$$pkg"/debian/*.substvars "$$pkg"/debian/*.debhelper.log \
			"$$pkg"/debian/*.postrm.debhelper; \
	done

test: test-unit test-static

test-unit:
	sh test/unit/run.sh

test-static:
	bash test/static/run.sh
