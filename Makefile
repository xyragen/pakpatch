# Copyright (C) 2026 Xyragen
# Proprietary Software
# All Rights Reserved.
#
# Use of this software is permitted only as authorized
# under an applicable license agreement.
#
# Unauthorized copying, modification, or redistribution
# of the source code is prohibited.

LUA ?= lua
LUAJIT ?= luajit

.PHONY: test test-lua test-luajit clean

test: test-lua test-luajit

test-lua:
	LUA=$(LUA) $(LUA) tests/run.lua

test-luajit:
	@if command -v $(LUAJIT) >/dev/null 2>&1; then \
		LUA=$(LUAJIT) $(LUAJIT) tests/run.lua; \
	else \
		echo "skipped: $(LUAJIT) not found"; \
	fi

clean:
	rm -f luac.out
