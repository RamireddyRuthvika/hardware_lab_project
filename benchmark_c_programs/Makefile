# Thin wrapper around build.sh / sim.sh / host.sh (Git Bash does not ship `make`: then call the .sh files directly)
BENCHES := bubble sieve crc32 fibrec matmul divgcd

.PHONY: all clean expected $(BENCHES)
all: $(BENCHES)

$(BENCHES):
	bash ./build.sh $@

sim-%:
	bash ./sim.sh $*

simall:
	@for b in $(BENCHES); do bash ./sim.sh $$b | grep -E "cycles|instructions|IPC|branches|a0 |RESULT" ; done

expected:
	@for b in $(BENCHES); do echo "$$b $$(bash ./host.sh $$b)"; done > expected.txt; cat expected.txt

clean:
	rm -rf build
