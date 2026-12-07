# Builds priv/power_rapl_erl.so from the C sources in this directory.
# Based on c_src.mk from erlang.mk by Loic Hoguin <essen@ninenines.eu>

CURDIR := $(shell pwd)
BASEDIR := $(abspath $(CURDIR)/..)

PROJECT = power_rapl_erl

ERL ?= erl
ERTS_INCLUDE_DIR ?= $(shell $(ERL) -noshell -eval "io:format(\"~ts/erts-~ts/include/\", [code:root_dir(), erlang:system_info(version)])." -s init stop)

C_SRC_DIR = $(CURDIR)
C_SRC_OUTPUT ?= $(BASEDIR)/priv/$(PROJECT).so

# System type and C compiler/flags.

UNAME_SYS := $(shell uname -s)
ifeq ($(UNAME_SYS), Darwin)
	CC ?= cc
	CFLAGS ?= -O3 -std=c99 -finline-functions -Wall -Wextra -Wmissing-prototypes
	LDFLAGS ?= -undefined dynamic_lookup
	# IOReport (energy on Apple Silicon) is a private framework shipped
	# with macOS; the SDK carries its stub library.
	LDLIBS += -framework CoreFoundation -lIOReport
else ifeq ($(UNAME_SYS), FreeBSD)
	CC ?= cc
	CFLAGS ?= -O3 -std=c99 -finline-functions -Wall -Wextra -Wmissing-prototypes
else ifeq ($(UNAME_SYS), Linux)
	CC ?= gcc
	CFLAGS ?= -O3 -std=gnu99 -finline-functions -Wall -Wextra -Wmissing-prototypes
	LDLIBS += -lpthread
endif

CFLAGS += -fPIC -I $(ERTS_INCLUDE_DIR)
LDLIBS += -lm
LDFLAGS += -shared

SOURCES := $(wildcard $(C_SRC_DIR)/*.c)
OBJECTS = $(SOURCES:.c=.o)

$(C_SRC_OUTPUT): $(OBJECTS)
	@mkdir -p $(BASEDIR)/priv/
	$(CC) $(OBJECTS) $(LDFLAGS) $(LDLIBS) -o $(C_SRC_OUTPUT)

%.o: %.c $(C_SRC_DIR)/energy.h
	$(CC) $(CFLAGS) $(CPPFLAGS) -c $< -o $@

clean:
	@rm -f $(C_SRC_OUTPUT) $(OBJECTS)

.PHONY: clean
