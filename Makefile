# Build without rebar3: `make` then `make shell`.
# With rebar3 installed you can use `rebar3 compile` / `rebar3 shell` instead.

ERLC ?= erlc
ERL ?= erl

SRC := $(wildcard src/*.erl)
BEAMS := $(patsubst src/%.erl,ebin/%.beam,$(SRC))

all: nif $(BEAMS) ebin/power_rapl_erl.app

nif:
	$(MAKE) -C c_src

ebin/%.beam: src/%.erl
	@mkdir -p ebin
	$(ERLC) +debug_info -o ebin $<

ebin/power_rapl_erl.app: src/power_rapl_erl.app.src
	@mkdir -p ebin
	cp $< $@

shell: all
	$(ERL) -pa ebin

clean:
	$(MAKE) -C c_src clean
	rm -rf ebin

.PHONY: all nif shell clean
