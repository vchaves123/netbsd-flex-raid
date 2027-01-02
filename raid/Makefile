# make               build the simulator, ./raid
# make test          build and run all tests
# make kernel-check  compile the core under the kernel restrictions
GNAT_BIN?=	/usr/pkg/gcc14-gnat/bin
RTS=		../hello_ada/rts
ADC=		../hello_ada/gnat.adc
CORE=		raid-layout raid-tables raid-metadata raid-parity raid-data raid-engine \
		raid-assembly raid-volume \
		raid-journal raid-map raid-service

ADAFLAGS=	-O2 -gnat2022 -gnata -gnato -gnatwa -gnatwJ -gnatwe
KFLAGS=		--RTS=${RTS} -gnatec=${ADC} -Icore -O2 -gnat2022 \
		-gnatwa -gnatw.X -gnatwJ -gnatwe -gnato -fno-pic -fno-pie \
		-fno-stack-protector -fno-omit-frame-pointer \
		-fno-asynchronous-unwind-tables -mcmodel=kernel \
		-mno-red-zone -mno-mmx -mno-sse -mno-avx -msoft-float
GNATMAKE=	PATH=${GNAT_BIN}:$$PATH gnatmake -q -Icore -Isim -Itests \
		-D build/obj

.PHONY: all test journal kernel-check clean

all:
	mkdir -p build/obj
	${CC} -Wall -Werror -O2 -c sim/pud_glue.c -o build/pud_glue.o
	${CC} -Wall -Werror -O2 -c sim/disk_glue.c -o build/disk_glue.o
	${CC} -Wall -Werror -O2 -c sim/module_glue.c -o build/module_glue.o
	${GNATMAKE} -o raid sim/raid_main.adb -cargs ${ADAFLAGS} \
	    -largs build/pud_glue.o build/disk_glue.o \
	    build/module_glue.o -lutil

test: all
	${GNATMAKE} -o build/test_core tests/test_core.adb -cargs ${ADAFLAGS} \
	    -largs build/pud_glue.o build/disk_glue.o \
	    build/module_glue.o -lutil
	build/test_core
	${MAKE} journal
	sh tests/run.sh

# Power losses with disks in memory
journal:
	mkdir -p build/ram
	PATH=${GNAT_BIN}:$$PATH gnatmake -q -Icore -Itests/ram -D build/ram \
	    -o build/test_journal tests/ram/test_journal.adb -cargs ${ADAFLAGS}
	build/test_journal

kernel-check:
	mkdir -p build/kernel
	for unit in ${CORE}; do \
	    ${GNAT_BIN}/gcc -c ${KFLAGS} core/$$unit.adb \
	        -o build/kernel/$$unit.o || exit 1; \
	done
	${GNAT_BIN}/gcc -c ${KFLAGS} core/raid-memory.ads \
	    -o build/kernel/raid-memory.o
	ld -r -o build/kernel/core.o build/kernel/raid-memory.o \
	    ${CORE:S,^,build/kernel/,:S,$,.o,}
	nm -u build/kernel/core.o

clean:
	rm -rf build raid *.ali
